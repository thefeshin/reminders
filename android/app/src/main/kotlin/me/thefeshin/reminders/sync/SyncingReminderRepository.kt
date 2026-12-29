package me.thefeshin.reminders.sync

import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import me.thefeshin.reminders.core.CompletedEntry
import me.thefeshin.reminders.core.CompletedLog
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.core.ReminderLine
import me.thefeshin.reminders.core.ReminderParser
import me.thefeshin.reminders.core.ReminderTSVLine
import me.thefeshin.reminders.core.appendReminder
import me.thefeshin.reminders.core.mergeReminderTexts
import me.thefeshin.reminders.core.mutateReminderLine
import me.thefeshin.reminders.core.reinsert
import me.thefeshin.reminders.core.removeReminder
import me.thefeshin.reminders.core.replaceReminder
import me.thefeshin.reminders.core.sameReminders
import me.thefeshin.reminders.data.CompletedKeepingAction
import me.thefeshin.reminders.data.CompletedKeepingResult
import me.thefeshin.reminders.data.DeleteCompletedResult
import me.thefeshin.reminders.data.MutatedReminderResult
import me.thefeshin.reminders.data.ReminderRepository
import me.thefeshin.reminders.data.RemindersAndCompleted
import me.thefeshin.reminders.data.RemovedReminderResult
import me.thefeshin.reminders.data.StorageDescriptor
import me.thefeshin.reminders.data.UndoCompleteRestoreAction
import java.io.File
import java.time.Instant
import java.time.ZoneId

/**
 * Backend-neutral syncing [ReminderRepository].
 *
 * - In local-only mode (`activeBackend.providerKind == LOCAL`), reads/writes `localDirectory`
 *   directly via [LocalAppBackend].
 * - When connected to a folder backend (SAF, or future OneDrive / Google Drive):
 *   - Every mutation reads fresh -> applies via `:core` -> writes with `expectedVersion`; on
 *     [WriteResult.Conflict], re-reads and re-applies up to [maxConflictRetries] times.
 *   - Keeps a local cache copy in `cacheDirectory` for offline viewing and alerts.
 *   - Persists an offline FIFO outbox (`outbox.json`) when the backend is unreachable and replays
 *     operations in order once reachable again.
 *   - Preserves two-file `completeKeeping` write order (`completed.tsv` first, `reminders.tsv`
 *     second) with rollback of `completed.tsv` on failure or concurrent disappearance.
 *   - Detects sync-client conflict copies and merges them via `:core`, moving merged copies to
 *     `Conflicts/` without ever deleting user files.
 */
class SyncingReminderRepository(
    val localDirectory: File,
    val cacheDirectory: File = File(localDirectory, "sync-cache"),
    val backupManager: BackupManager = BackupManager(File(localDirectory, BackupManager.DEFAULT_DIR_NAME)),
    initialBackend: FolderBackend? = null,
    private val maxConflictRetries: Int = DEFAULT_MAX_CONFLICT_RETRIES,
    private val zoneProvider: () -> ZoneId = ZoneId::systemDefault,
    private val nowProvider: () -> Instant = Instant::now,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO
) : ReminderRepository {

    companion object {
        const val REMINDERS_FILE_NAME = "reminders.tsv"
        const val COMPLETED_FILE_NAME = "completed.tsv"
        const val OUTBOX_FILE_NAME = "outbox.json"
        const val RECOVERY_FILE_NAME = "recovery.json"
        const val DEFAULT_MAX_CONFLICT_RETRIES = 6
    }

    private class UnverifiedWriteException(
        val fileName: String,
        val intendedText: String,
        val resultValue: Any?,
        message: String
    ) : BackendException(
        message = message,
        isOfflineOrTransient = false,
        isUnverifiedWrite = true
    )

    private val localBackend = LocalAppBackend(
        directory = localDirectory,
        displayName = "This phone",
        providerKind = SyncProviderKind.LOCAL,
        ioDispatcher = ioDispatcher
    )

    @Volatile
    private var activeBackend: FolderBackend = initialBackend ?: localBackend

    private val outboxStore = OutboxStore(File(cacheDirectory, OUTBOX_FILE_NAME))
    private val recoveryStore = RecoveryStateStore(File(cacheDirectory, RECOVERY_FILE_NAME))
    private val cacheRemindersFile: File get() = File(cacheDirectory, REMINDERS_FILE_NAME)
    private val cacheCompletedFile: File get() = File(cacheDirectory, COMPLETED_FILE_NAME)

    private val mutex = Mutex()

    @Volatile
    private var lastSyncedAt: Instant? = null

    private val _syncState = MutableStateFlow(buildInitialSyncState(activeBackend))
    val syncState: StateFlow<SyncState> = _syncState.asStateFlow()

    /**
     * Test-only seam invoked between step 1 (`completed.tsv` write) and step 2 (`reminders.tsv`
     * write) inside [completeKeeping], enabling deterministic rollback testing.
     */
    internal var onBeforeCompleteKeepingActiveWrite: (suspend () -> Unit)? = null

    override val storageDescriptor: StorageDescriptor
        get() {
            val backend = activeBackend
            return if (backend.providerKind == SyncProviderKind.LOCAL) {
                StorageDescriptor(
                    displayLabel = "Stored on this phone",
                    isLocal = true,
                    providerKind = SyncProviderKind.LOCAL,
                    folderName = null
                )
            } else {
                StorageDescriptor(
                    displayLabel = "Synced with “${backend.displayName}”",
                    isLocal = false,
                    providerKind = backend.providerKind,
                    folderName = backend.displayName
                )
            }
        }

    val currentBackend: FolderBackend get() = activeBackend

    private fun buildInitialSyncState(backend: FolderBackend): SyncState {
        if (backend.providerKind == SyncProviderKind.LOCAL) {
            return SyncState(
                providerKind = SyncProviderKind.LOCAL,
                folderName = null,
                status = SyncStatus.LocalOnly,
                conflictCopies = emptyList()
            )
        }
        val pending = outboxStore.size()
        val pendingPushes = recoveryStore.readPendingPushFiles()
        return SyncState(
            providerKind = backend.providerKind,
            folderName = backend.displayName,
            status = when {
                pendingPushes.isNotEmpty() -> SyncStatus.Error(
                    message = SafTreeBackend.unverifiedWriteMessage(backend.displayName),
                    pendingCount = pending + pendingPushes.size
                )
                pending > 0 -> SyncStatus.PendingOffline(pendingCount = pending, lastSyncedAt = null)
                else -> SyncStatus.Syncing(lastSyncedAt = null)
            },
            conflictCopies = emptyList()
        )
    }

    /**
     * Configures the active backend (used on startup after reading persisted [SyncFolderConfig]).
     */
    suspend fun configureBackend(backend: FolderBackend) = withIoLock {
        activeBackend = backend
        if (backend.providerKind == SyncProviderKind.LOCAL) {
            lastSyncedAt = null
            _syncState.value = SyncState(
                providerKind = SyncProviderKind.LOCAL,
                folderName = null,
                status = SyncStatus.LocalOnly,
                conflictCopies = emptyList()
            )
        } else {
            val pending = outboxStore.size()
            _syncState.value = SyncState(
                providerKind = backend.providerKind,
                folderName = backend.displayName,
                status = if (pending > 0) {
                    SyncStatus.PendingOffline(pendingCount = pending, lastSyncedAt = lastSyncedAt)
                } else {
                    SyncStatus.Syncing(lastSyncedAt = lastSyncedAt)
                },
                conflictCopies = _syncState.value.conflictCopies
            )
        }
    }

    /**
     * Reads reminders directly from local storage or the sync cache without touching the remote
     * backend. Used by alerts and offline startup.
     */
    override suspend fun loadCachedReminders(): List<Reminder> = withIoLock {
        val text = if (isRemoteLocked()) {
            readFileUtf8OrEmpty(cacheRemindersFile)
        } else {
            readFileUtf8OrEmpty(File(localDirectory, REMINDERS_FILE_NAME))
        }
        ReminderParser.parseReminders(from = text, zone = zoneProvider())
    }

    /**
     * Performs a full sync cycle: drains any queued outbox operations in FIFO order, pulls fresh
     * `reminders.tsv` and `completed.tsv` into the local cache, and detects sync-client conflict
     * copies. If the backend is unreachable, preserves and returns the local cache.
     */
    suspend fun sync(): RemindersAndCompleted = withIoLock {
        if (!isRemoteLocked()) {
            val remindersText = readBackendTextOrEmptyLocked(localBackend, REMINDERS_FILE_NAME)
            val completedText = readBackendTextOrEmptyLocked(localBackend, COMPLETED_FILE_NAME)
            val zone = zoneProvider()
            publishStateLocked(SyncStatus.LocalOnly, emptyList())
            return@withIoLock RemindersAndCompleted(
                reminders = ReminderParser.parseReminders(from = remindersText, zone = zone),
                completed = if (completedText.isEmpty()) emptyList() else CompletedLog.entries(completedText, zone)
            )
        }

        val backend = activeBackend
        val zone = zoneProvider()
        publishStateLocked(
            SyncStatus.Syncing(
                lastSyncedAt = lastSyncedAt,
                pendingCount = outboxStore.size() + recoveryStore.readPendingPushFiles().size
            )
        )

        // 0. If a previous write couldn't be verified, retry pushing from local cache FIRST
        // instead of reading the potentially truncated remote file as truth.
        val pushFailure = flushPendingCachePushesLocked(backend)
        if (pushFailure != null) {
            val totalPending = outboxStore.size() + recoveryStore.readPendingPushFiles().size
            val status = when {
                pushFailure.isPermissionRevoked -> SyncStatus.Error(
                    message = pushFailure.message,
                    pendingCount = totalPending,
                    isPermissionRevoked = true
                )
                pushFailure.isOfflineOrTransient -> SyncStatus.PendingOffline(
                    pendingCount = totalPending,
                    lastSyncedAt = lastSyncedAt,
                    message = pushFailure.message
                )
                else -> SyncStatus.Error(
                    message = pushFailure.message,
                    pendingCount = totalPending,
                    isPermissionRevoked = false
                )
            }
            publishStateLocked(status)
            return@withIoLock readCachePairLocked(zone)
        }

        // 1. Drain outbox strictly in FIFO order before pulling fresh files.
        val drainFailure = drainOutboxLocked(backend)
        if (drainFailure != null) {
            val pending = outboxStore.size() + recoveryStore.readPendingPushFiles().size
            val status = when {
                drainFailure.isPermissionRevoked -> SyncStatus.Error(
                    message = drainFailure.message,
                    pendingCount = pending,
                    isPermissionRevoked = true
                )
                drainFailure.isOfflineOrTransient -> SyncStatus.PendingOffline(
                    pendingCount = pending,
                    lastSyncedAt = lastSyncedAt,
                    message = drainFailure.message
                )
                else -> SyncStatus.Error(
                    message = drainFailure.message,
                    pendingCount = pending,
                    isPermissionRevoked = false
                )
            }
            publishStateLocked(status)
            return@withIoLock readCachePairLocked(zone)
        }

        // 2. Pull fresh files from backend into local cache, guarding against truncated/incomplete copies.
        try {
            val remindersSnapshot = backend.read(REMINDERS_FILE_NAME)
            val completedSnapshot = backend.read(COMPLETED_FILE_NAME)

            val previousCachedReminders = readFileUtf8OrEmpty(cacheRemindersFile)
            val completedText = if (completedSnapshot != null) {
                Utf8Strict.decode(completedSnapshot.bytes, COMPLETED_FILE_NAME)
            } else {
                ""
            }

            val conflicts = try {
                ConflictCopyDetector.detect(backend.listNames())
            } catch (_: Throwable) {
                _syncState.value.conflictCopies
            }

            if (remindersSnapshot == null) {
                writeCacheCompletedLocked(completedText)
                publishStateLocked(
                    status = SyncStatus.Error(
                        message = "No reminders.tsv in “${backend.displayName}”. Pull down to retry or choose another folder.",
                        pendingCount = 0
                    ),
                    conflicts = conflicts,
                    incompleteRemoteCopy = null
                )
                return@withIoLock readCachePairLocked(zone)
            }

            val remindersText = Utf8Strict.decode(remindersSnapshot.bytes, REMINDERS_FILE_NAME)
            val incompleteCheck = IncompleteRemoteDetector.inspect(
                remoteText = remindersText,
                lastSyncedText = previousCachedReminders,
                localDeletes = 0,
                zone = zone
            )

            if (incompleteCheck.isSuspicious) {
                // Do not silently adopt a truncated/incomplete remote file: keep local cache and ask the user.
                val incomplete = IncompleteRemoteCopy(
                    folderName = backend.displayName,
                    remoteText = remindersText,
                    remoteVersion = remindersSnapshot.version,
                    remoteCount = incompleteCheck.remoteCount,
                    localCount = incompleteCheck.localCount,
                    reason = incompleteCheck.reason ?: "The folder’s copy is much shorter than this phone’s."
                )
                publishStateLocked(
                    status = SyncStatus.Error(
                        message = "The folder’s copy looks incomplete",
                        pendingCount = 0
                    ),
                    conflicts = conflicts,
                    incompleteRemoteCopy = incomplete
                )
                return@withIoLock readCachePairLocked(zone)
            }

            writeCacheLocked(remindersText = remindersText, completedText = completedText)

            val syncedAt = nowProvider()
            lastSyncedAt = syncedAt
            publishStateLocked(
                status = SyncStatus.Synced(syncedAt),
                conflicts = conflicts,
                incompleteRemoteCopy = null
            )

            RemindersAndCompleted(
                reminders = ReminderParser.parseReminders(from = remindersText, zone = zone),
                completed = if (completedText.isEmpty()) emptyList() else CompletedLog.entries(completedText, zone)
            )
        } catch (e: BackendException) {
            val status = when {
                e.isPermissionRevoked -> SyncStatus.Error(
                    message = e.message,
                    pendingCount = outboxStore.size(),
                    isPermissionRevoked = true
                )
                e.isOfflineOrTransient -> SyncStatus.Offline(
                    lastSyncedAt = lastSyncedAt,
                    message = e.message
                )
                else -> SyncStatus.Error(
                    message = e.message,
                    pendingCount = outboxStore.size(),
                    isPermissionRevoked = false
                )
            }
            publishStateLocked(status)
            readCachePairLocked(zone)
        }
    }

    override suspend fun loadReminders(): List<Reminder> = sync().reminders

    override suspend fun loadCompleted(): List<CompletedEntry> = withIoLock {
        val zone = zoneProvider()
        if (!isRemoteLocked()) {
            val text = readBackendTextOrEmptyLocked(localBackend, COMPLETED_FILE_NAME)
            return@withIoLock if (text.isEmpty()) emptyList() else CompletedLog.entries(text, zone)
        }
        val cached = readFileUtf8OrEmpty(cacheCompletedFile)
        if (cached.isEmpty()) emptyList() else CompletedLog.entries(cached, zone)
    }

    // MARK: - Mutations

    override suspend fun addReminder(line: String): List<Reminder> = withIoLock {
        val op = SyncOperation.AddReminder(line)
        val zone = zoneProvider()
        runMutationLocked(
            op = op,
            applyRemote = { backend ->
                val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                    val updated = applyAddReminderText(line, current)
                    updated to ReminderParser.parseReminders(from = updated, zone = zone)
                }
                writeCacheRemindersLocked(rmw.text)
                rmw.value
            },
            applyOfflineCache = {
                val current = readFileUtf8OrEmpty(cacheRemindersFile)
                val updated = applyAddReminderText(line, current)
                writeCacheRemindersLocked(updated)
                ReminderParser.parseReminders(from = updated, zone = zone)
            }
        )
    }

    override suspend fun updateReminder(id: String, line: String): List<Reminder> = withIoLock {
        val op = SyncOperation.UpdateReminder(id = id, line = line)
        val zone = zoneProvider()
        runMutationLocked(
            op = op,
            applyRemote = { backend ->
                val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                    val updated = applyUpdateReminderText(id, line, current)
                    updated to ReminderParser.parseReminders(from = updated, zone = zone)
                }
                writeCacheRemindersLocked(rmw.text)
                rmw.value
            },
            applyOfflineCache = {
                val current = readFileUtf8OrEmpty(cacheRemindersFile)
                val updated = applyUpdateReminderText(id, line, current)
                writeCacheRemindersLocked(updated)
                ReminderParser.parseReminders(from = updated, zone = zone)
            }
        )
    }

    override suspend fun setSubtask(id: String, subtaskId: String, done: Boolean): MutatedReminderResult? = withIoLock {
        val op = SyncOperation.SetSubtask(reminderId = id, subtaskId = subtaskId, done = done)
        val zone = zoneProvider()
        runMutationLocked(
            op = op,
            applyRemote = { backend ->
                val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                    val mutated = mutateReminderLine(id = id, inText = current) { tsv ->
                        tsv.settingSubtask(id = subtaskId, done = done)
                    } ?: return@readModifyWriteBackendLocked current to null
                    mutated.text to MutatedReminderResult(
                        reminders = ReminderParser.parseReminders(from = mutated.text, zone = zone),
                        oldLine = mutated.oldLine,
                        newLine = mutated.newLine
                    )
                }
                writeCacheRemindersLocked(rmw.text)
                rmw.value
            },
            applyOfflineCache = {
                val current = readFileUtf8OrEmpty(cacheRemindersFile)
                val mutated = mutateReminderLine(id = id, inText = current) { tsv ->
                    tsv.settingSubtask(id = subtaskId, done = done)
                } ?: return@runMutationLocked null
                writeCacheRemindersLocked(mutated.text)
                MutatedReminderResult(
                    reminders = ReminderParser.parseReminders(from = mutated.text, zone = zone),
                    oldLine = mutated.oldLine,
                    newLine = mutated.newLine
                )
            }
        )
    }

    override suspend fun advanceRepeating(id: String, now: Instant, zone: ZoneId): MutatedReminderResult? = withIoLock {
        val op = SyncOperation.AdvanceRepeating(id = id, nowEpochMillis = now.toEpochMilli(), zoneId = zone.id)
        runMutationLocked(
            op = op,
            applyRemote = { backend ->
                val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                    val mutated = mutateReminderLine(id = id, inText = current) { tsv ->
                        tsv.advancedForCompletion(now = now, zone = zone)?.line
                    } ?: return@readModifyWriteBackendLocked current to null
                    mutated.text to MutatedReminderResult(
                        reminders = ReminderParser.parseReminders(from = mutated.text, zone = zone),
                        oldLine = mutated.oldLine,
                        newLine = mutated.newLine
                    )
                }
                writeCacheRemindersLocked(rmw.text)
                rmw.value
            },
            applyOfflineCache = {
                val current = readFileUtf8OrEmpty(cacheRemindersFile)
                val mutated = mutateReminderLine(id = id, inText = current) { tsv ->
                    tsv.advancedForCompletion(now = now, zone = zone)?.line
                } ?: return@runMutationLocked null
                writeCacheRemindersLocked(mutated.text)
                MutatedReminderResult(
                    reminders = ReminderParser.parseReminders(from = mutated.text, zone = zone),
                    oldLine = mutated.oldLine,
                    newLine = mutated.newLine
                )
            }
        )
    }

    override suspend fun mutateReminder(
        id: String,
        transform: (ReminderTSVLine) -> ReminderTSVLine?
    ): MutatedReminderResult? = withIoLock {
        val zone = zoneProvider()
        val backend = activeBackend
        if (!isRemoteLocked()) {
            val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                val mutated = mutateReminderLine(id = id, inText = current, transform = transform)
                    ?: return@readModifyWriteBackendLocked current to null
                mutated.text to MutatedReminderResult(
                    reminders = ReminderParser.parseReminders(from = mutated.text, zone = zone),
                    oldLine = mutated.oldLine,
                    newLine = mutated.newLine
                )
            }
            return@withIoLock rmw.value
        }

        // Flush any pending cache push or outbox before applying generic mutation remotely.
        val pushErr = flushPendingCachePushesLocked(backend)
        if (pushErr != null) {
            val local = applyGenericMutateToCacheOnlyLocked(id, transform, zone)
            recoveryStore.markPendingPush(REMINDERS_FILE_NAME)
            publishRecoveryFailureLocked(pushErr)
            return@withIoLock local
        }
        val drainErr = if (outboxStore.size() > 0) drainOutboxLocked(backend) else null
        if (drainErr != null) {
            if (!drainErr.isOfflineOrTransient) throw drainErr
            return@withIoLock applyGenericMutateOfflineLocked(id, transform, zone, drainErr.message)
        }

        try {
            val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                val mutated = mutateReminderLine(id = id, inText = current, transform = transform)
                    ?: return@readModifyWriteBackendLocked current to null
                mutated.text to MutatedReminderResult(
                    reminders = ReminderParser.parseReminders(from = mutated.text, zone = zone),
                    oldLine = mutated.oldLine,
                    newLine = mutated.newLine
                )
            }
            writeCacheRemindersLocked(rmw.text)
            markSyncedAfterWriteLocked()
            rmw.value
        } catch (e: UnverifiedWriteException) {
            handleUnverifiedWriteLocked(e)
            @Suppress("UNCHECKED_CAST")
            e.resultValue as MutatedReminderResult?
        } catch (e: BackendException) {
            if (e.isOfflineOrTransient) {
                applyGenericMutateOfflineLocked(id, transform, zone, e.message)
            } else {
                publishErrorLocked(e)
                throw e
            }
        }
    }

    private fun applyGenericMutateToCacheOnlyLocked(
        id: String,
        transform: (ReminderTSVLine) -> ReminderTSVLine?,
        zone: ZoneId
    ): MutatedReminderResult? {
        val current = readFileUtf8OrEmpty(cacheRemindersFile)
        val mutated = mutateReminderLine(id = id, inText = current, transform = transform) ?: return null
        writeCacheRemindersLocked(mutated.text)
        return MutatedReminderResult(
            reminders = ReminderParser.parseReminders(from = mutated.text, zone = zone),
            oldLine = mutated.oldLine,
            newLine = mutated.newLine
        )
    }

    private fun applyGenericMutateOfflineLocked(
        id: String,
        transform: (ReminderTSVLine) -> ReminderTSVLine?,
        zone: ZoneId,
        reason: String?
    ): MutatedReminderResult? {
        val current = readFileUtf8OrEmpty(cacheRemindersFile)
        val mutated = mutateReminderLine(id = id, inText = current, transform = transform) ?: return null
        writeCacheRemindersLocked(mutated.text)
        outboxStore.enqueue(SyncOperation.UpdateReminder(id = id, line = mutated.newLine))
        publishStateLocked(
            SyncStatus.PendingOffline(
                pendingCount = outboxStore.size(),
                lastSyncedAt = lastSyncedAt,
                message = reason
            )
        )
        return MutatedReminderResult(
            reminders = ReminderParser.parseReminders(from = mutated.text, zone = zone),
            oldLine = mutated.oldLine,
            newLine = mutated.newLine
        )
    }

    override suspend fun deleteReminder(id: String): RemovedReminderResult? = withIoLock {
        val op = SyncOperation.DeleteReminder(id)
        val zone = zoneProvider()
        runMutationLocked(
            op = op,
            applyRemote = { backend ->
                val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                    val removal = removeReminder(id = id, from = current)
                        ?: return@readModifyWriteBackendLocked current to null
                    removal.text to RemovedReminderResult(
                        removedLine = removal.removedLine,
                        index = removal.index,
                        reminders = ReminderParser.parseReminders(from = removal.text, zone = zone)
                    )
                }
                writeCacheRemindersLocked(rmw.text)
                rmw.value
            },
            applyOfflineCache = {
                val current = readFileUtf8OrEmpty(cacheRemindersFile)
                val removal = removeReminder(id = id, from = current) ?: return@runMutationLocked null
                writeCacheRemindersLocked(removal.text)
                RemovedReminderResult(
                    removedLine = removal.removedLine,
                    index = removal.index,
                    reminders = ReminderParser.parseReminders(from = removal.text, zone = zone)
                )
            }
        )
    }

    override suspend fun reinsertReminder(line: String, index: Int): List<Reminder> = withIoLock {
        val op = SyncOperation.ReinsertReminder(line = line, index = index)
        val zone = zoneProvider()
        runMutationLocked(
            op = op,
            applyRemote = { backend ->
                val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                    val updated = reinsert(line = line, at = index, into = current)
                    updated to ReminderParser.parseReminders(from = updated, zone = zone)
                }
                writeCacheRemindersLocked(rmw.text)
                rmw.value
            },
            applyOfflineCache = {
                val current = readFileUtf8OrEmpty(cacheRemindersFile)
                val updated = reinsert(line = line, at = index, into = current)
                writeCacheRemindersLocked(updated)
                ReminderParser.parseReminders(from = updated, zone = zone)
            }
        )
    }

    override suspend fun completeKeeping(id: String, now: Instant): CompletedKeepingResult? = withIoLock {
        val zone = zoneProvider()
        val op = SyncOperation.CompleteKeeping(
            id = id,
            nowEpochMillis = now.toEpochMilli(),
            zoneId = zone.id
        )
        runMutationLocked(
            op = op,
            applyRemote = { backend ->
                executeCompleteKeepingOnBackendLocked(backend, id, now, zone)
            },
            applyOfflineCache = {
                applyCompleteKeepingToCacheLocked(id, now, zone)
            }
        )
    }

    override suspend fun undoCompleteKeeping(
        completedLine: String,
        restoreAction: UndoCompleteRestoreAction
    ): RemindersAndCompleted = withIoLock {
        val zone = zoneProvider()
        val op = when (restoreAction) {
            is UndoCompleteRestoreAction.Reinsert -> SyncOperation.UndoCompleteKeepingReinsert(
                completedLine = completedLine,
                line = restoreAction.line,
                index = restoreAction.index
            )
            is UndoCompleteRestoreAction.Replace -> SyncOperation.UndoCompleteKeepingReplace(
                completedLine = completedLine,
                id = restoreAction.id,
                line = restoreAction.line
            )
        }
        runMutationLocked(
            op = op,
            applyRemote = { backend ->
                executeUndoCompleteKeepingOnBackendLocked(backend, completedLine, restoreAction, zone)
            },
            applyOfflineCache = {
                applyUndoCompleteKeepingToCacheLocked(completedLine, restoreAction, zone)
            }
        )
    }

    override suspend fun restoreCompleted(exactLine: String): RemindersAndCompleted? = withIoLock {
        val zone = zoneProvider()
        val op = SyncOperation.RestoreCompleted(exactLine)
        runMutationLocked(
            op = op,
            applyRemote = { backend ->
                executeRestoreCompletedOnBackendLocked(backend, exactLine, zone)
            },
            applyOfflineCache = {
                applyRestoreCompletedToCacheLocked(exactLine, zone)
            }
        )
    }

    override suspend fun deleteCompleted(exactLine: String): DeleteCompletedResult = withIoLock {
        val zone = zoneProvider()
        val op = SyncOperation.DeleteCompleted(exactLine)
        runMutationLocked(
            op = op,
            applyRemote = { backend ->
                val rmw = readModifyWriteBackendLocked(backend, COMPLETED_FILE_NAME, missingAsEmpty = true) { current ->
                    val removed = CompletedLog.removing(exactLine = exactLine, from = current)
                    removed.text to DeleteCompletedResult(
                        completed = if (removed.text.isEmpty()) emptyList() else CompletedLog.entries(removed.text, zone),
                        removed = removed.removed
                    )
                }
                writeCacheCompletedLocked(rmw.text)
                rmw.value
            },
            applyOfflineCache = {
                val current = readFileUtf8OrEmpty(cacheCompletedFile)
                val removed = CompletedLog.removing(exactLine = exactLine, from = current)
                writeCacheCompletedLocked(removed.text)
                DeleteCompletedResult(
                    completed = if (removed.text.isEmpty()) emptyList() else CompletedLog.entries(removed.text, zone),
                    removed = removed.removed
                )
            }
        )
    }

    override suspend fun appendCompleted(exactLine: String): List<CompletedEntry> = withIoLock {
        val zone = zoneProvider()
        val op = SyncOperation.AppendCompleted(exactLine)
        runMutationLocked(
            op = op,
            applyRemote = { backend ->
                val rmw = readModifyWriteBackendLocked(backend, COMPLETED_FILE_NAME, missingAsEmpty = true) { current ->
                    val updated = CompletedLog.appending(entryLine = exactLine, to = current)
                    updated to CompletedLog.entries(inText = updated, zone = zone)
                }
                writeCacheCompletedLocked(rmw.text)
                rmw.value
            },
            applyOfflineCache = {
                val current = readFileUtf8OrEmpty(cacheCompletedFile)
                val updated = CompletedLog.appending(entryLine = exactLine, to = current)
                writeCacheCompletedLocked(updated)
                CompletedLog.entries(inText = updated, zone = zone)
            }
        )
    }

    override suspend fun clearCompleted(): List<CompletedEntry> = withIoLock {
        val op = SyncOperation.ClearCompleted
        runMutationLocked(
            op = op,
            applyRemote = { backend ->
                val rmw = readModifyWriteBackendLocked(backend, COMPLETED_FILE_NAME, missingAsEmpty = true) { current ->
                    if (current.isNotEmpty()) {
                        backupManager.backup(text = current, label = "clear", prefix = "completed")
                    }
                    "" to emptyList<CompletedEntry>()
                }
                writeCacheCompletedLocked(rmw.text)
                rmw.value
            },
            applyOfflineCache = {
                val current = readFileUtf8OrEmpty(cacheCompletedFile)
                if (current.isNotEmpty()) {
                    backupManager.backup(text = current, label = "clear", prefix = "completed")
                }
                writeCacheCompletedLocked("")
                emptyList()
            }
        )
    }

    override suspend fun seedFrom(remindersFile: File?, completedFile: File?) = withIoLock {
        if (remindersFile != null && remindersFile.exists() && remindersFile.isFile) {
            val content = Utf8Strict.decode(remindersFile.readBytes(), remindersFile.name)
            LocalAppBackend.atomicWriteBytes(File(localDirectory, REMINDERS_FILE_NAME), Utf8Strict.encode(content))
            if (isRemoteLocked()) {
                writeCacheRemindersLocked(content)
            }
        }
        if (completedFile != null && completedFile.exists() && completedFile.isFile) {
            val content = Utf8Strict.decode(completedFile.readBytes(), completedFile.name)
            LocalAppBackend.atomicWriteBytes(File(localDirectory, COMPLETED_FILE_NAME), Utf8Strict.encode(content))
            if (isRemoteLocked()) {
                writeCacheCompletedLocked(content)
            }
        }
    }

    // MARK: - Connect Flow & Stop Syncing

    /**
     * Inspects [candidate] against the phone's current reminders and completed log:
     * - Folder empty / no `reminders.tsv` -> copies this phone's files into [candidate] and connects.
     * - Folder has reminders and phone has none (or both match) -> connects using the folder's files.
     * - Both sides have differing reminders -> returns [ConnectInspection.NeedsMergeDecision].
     */
    suspend fun inspectAndConnect(candidate: FolderBackend): ConnectInspection = withIoLock {
        val zone = zoneProvider()
        val currentRemindersText = readCurrentDeviceTextLocked(REMINDERS_FILE_NAME)
        val currentCompletedText = readCurrentDeviceTextLocked(COMPLETED_FILE_NAME)

        val folderRemindersSnapshot = candidate.read(REMINDERS_FILE_NAME)
        val folderCompletedSnapshot = candidate.read(COMPLETED_FILE_NAME)

        val folderRemindersText = folderRemindersSnapshot?.let {
            Utf8Strict.decode(it.bytes, REMINDERS_FILE_NAME)
        }
        val folderCompletedText = folderCompletedSnapshot?.let {
            Utf8Strict.decode(it.bytes, COMPLETED_FILE_NAME)
        } ?: ""

        val folderReminders = ReminderParser.parseReminders(from = folderRemindersText ?: "", zone = zone)
        val deviceReminders = ReminderParser.parseReminders(from = currentRemindersText, zone = zone)

        if (folderRemindersText == null || folderReminders.isEmpty()) {
            // Folder empty / no reminders.tsv: copy this phone's files in.
            if (!folderRemindersText.isNullOrEmpty()) {
                backupManager.backup(text = folderRemindersText, label = "folder", prefix = "reminders")
            }
            writeExactWithRetryLocked(
                backend = candidate,
                fileName = REMINDERS_FILE_NAME,
                initialExpectedVersion = folderRemindersSnapshot?.version,
                desiredText = { currentRemindersText }
            )
            val finalCompleted = mergeCompletedIfNeededLocked(
                candidate = candidate,
                folderCompletedText = folderCompletedText,
                folderCompletedVersion = folderCompletedSnapshot?.version,
                deviceCompletedText = currentCompletedText
            )
            activateConnectedBackendLocked(
                candidate = candidate,
                remindersText = currentRemindersText,
                completedText = finalCompleted
            )
            return@withIoLock ConnectInspection.ConnectedDirectly(
                remindersCount = deviceReminders.size,
                copiedFromDevice = true
            )
        }

        if (deviceReminders.isEmpty() || sameReminders(folderRemindersText, currentRemindersText)) {
            // Phone has none (or identical): use folder's reminders, merging any completed history.
            val finalCompleted = mergeCompletedIfNeededLocked(
                candidate = candidate,
                folderCompletedText = folderCompletedText,
                folderCompletedVersion = folderCompletedSnapshot?.version,
                deviceCompletedText = currentCompletedText
            )
            activateConnectedBackendLocked(
                candidate = candidate,
                remindersText = folderRemindersText,
                completedText = finalCompleted
            )
            return@withIoLock ConnectInspection.ConnectedDirectly(
                remindersCount = folderReminders.size,
                copiedFromDevice = false
            )
        }

        // Both sides have differing reminders: ask the user how to combine them.
        val merged = mergeReminderTexts(folder = folderRemindersText, device = currentRemindersText)
        val mergedCount = ReminderParser.parseReminders(from = merged.text, zone = zone).size
        val mergedCompleted = CompletedLog.merging(folder = folderCompletedText, device = currentCompletedText)

        ConnectInspection.NeedsMergeDecision(
            PendingFolderMerge(
                folderName = candidate.displayName,
                providerKind = candidate.providerKind,
                folderText = folderRemindersText,
                folderVersion = folderRemindersSnapshot.version,
                deviceText = currentRemindersText,
                folderCount = folderReminders.size,
                deviceCount = deviceReminders.size,
                mergedText = merged.text,
                mergedCount = mergedCount,
                folderCompletedText = folderCompletedText,
                folderCompletedVersion = folderCompletedSnapshot?.version,
                deviceCompletedText = currentCompletedText,
                mergedCompletedText = mergedCompleted
            )
        )
    }

    /**
     * Applies the user's [choice] for a [PendingFolderMerge], always writing a local backup of the
     * overwritten side to `filesDir/Backups/` before replacing any file.
     */
    suspend fun resolvePendingMerge(
        candidate: FolderBackend,
        pending: PendingFolderMerge,
        choice: FolderMergeChoice
    ): RemindersAndCompleted = withIoLock {
        val zone = zoneProvider()
        val finalRemindersText: String
        val finalCompletedText: String

        when (choice) {
            FolderMergeChoice.MERGE -> {
                backupManager.backup(text = pending.folderText, label = "folder", prefix = "reminders")
                val written = readModifyWriteBackendLocked(candidate, REMINDERS_FILE_NAME, missingAsEmpty = true) { fresh ->
                    mergeReminderTexts(folder = fresh, device = pending.deviceText).text to Unit
                }
                finalRemindersText = written.text
                finalCompletedText = if (
                    pending.mergedCompletedText.isNotEmpty() &&
                    pending.mergedCompletedText != pending.folderCompletedText
                ) {
                    if (pending.folderCompletedText.isNotEmpty()) {
                        backupManager.backup(text = pending.folderCompletedText, label = "folder", prefix = "completed")
                    }
                    readModifyWriteBackendLocked(candidate, COMPLETED_FILE_NAME, missingAsEmpty = true) { fresh ->
                        CompletedLog.merging(folder = fresh, device = pending.deviceCompletedText) to Unit
                    }.text
                } else {
                    pending.folderCompletedText
                }
            }

            FolderMergeChoice.USE_FOLDER -> {
                backupManager.backup(text = pending.deviceText, label = "device", prefix = "reminders")
                if (pending.deviceCompletedText.isNotEmpty()) {
                    backupManager.backup(text = pending.deviceCompletedText, label = "device", prefix = "completed")
                }
                finalRemindersText = pending.folderText
                finalCompletedText = pending.folderCompletedText
            }

            FolderMergeChoice.USE_DEVICE -> {
                backupManager.backup(text = pending.folderText, label = "folder", prefix = "reminders")
                writeExactWithRetryLocked(
                    backend = candidate,
                    fileName = REMINDERS_FILE_NAME,
                    initialExpectedVersion = pending.folderVersion,
                    desiredText = { pending.deviceText }
                )
                finalRemindersText = pending.deviceText
                finalCompletedText = if (
                    pending.deviceCompletedText != pending.folderCompletedText &&
                    (pending.deviceCompletedText.isNotEmpty() || pending.folderCompletedText.isNotEmpty())
                ) {
                    if (pending.folderCompletedText.isNotEmpty()) {
                        backupManager.backup(text = pending.folderCompletedText, label = "folder", prefix = "completed")
                    }
                    writeExactWithRetryLocked(
                        backend = candidate,
                        fileName = COMPLETED_FILE_NAME,
                        initialExpectedVersion = pending.folderCompletedVersion,
                        desiredText = { pending.deviceCompletedText }
                    )
                    pending.deviceCompletedText
                } else {
                    pending.folderCompletedText
                }
            }
        }

        activateConnectedBackendLocked(
            candidate = candidate,
            remindersText = finalRemindersText,
            completedText = finalCompletedText
        )

        RemindersAndCompleted(
            reminders = ReminderParser.parseReminders(from = finalRemindersText, zone = zone),
            completed = if (finalCompletedText.isEmpty()) {
                emptyList()
            } else {
                CompletedLog.entries(finalCompletedText, zone)
            }
        )
    }

    /**
     * Stops syncing with the connected folder and returns to local storage, preserving a local
     * copy of reminders and completed history in `localDirectory`. The folder itself is untouched.
     */
    suspend fun stopSyncing(): RemindersAndCompleted = withIoLock {
        val zone = zoneProvider()
        val remindersText: String
        val completedText: String

        if (isRemoteLocked()) {
            val currentBackend = activeBackend
            val hasPending = outboxStore.size() > 0 ||
                recoveryStore.readPendingPushFiles().isNotEmpty() ||
                _syncState.value.incompleteRemoteCopy != null
            remindersText = if (!hasPending) {
                try {
                    currentBackend.read(REMINDERS_FILE_NAME)?.let {
                        Utf8Strict.decode(it.bytes, REMINDERS_FILE_NAME)
                    } ?: readFileUtf8OrEmpty(cacheRemindersFile)
                } catch (_: Throwable) {
                    readFileUtf8OrEmpty(cacheRemindersFile)
                }
            } else {
                readFileUtf8OrEmpty(cacheRemindersFile)
            }

            completedText = if (!hasPending) {
                try {
                    currentBackend.read(COMPLETED_FILE_NAME)?.let {
                        Utf8Strict.decode(it.bytes, COMPLETED_FILE_NAME)
                    } ?: readFileUtf8OrEmpty(cacheCompletedFile)
                } catch (_: Throwable) {
                    readFileUtf8OrEmpty(cacheCompletedFile)
                }
            } else {
                readFileUtf8OrEmpty(cacheCompletedFile)
            }

            LocalAppBackend.atomicWriteBytes(
                File(localDirectory, REMINDERS_FILE_NAME),
                Utf8Strict.encode(remindersText)
            )
            LocalAppBackend.atomicWriteBytes(
                File(localDirectory, COMPLETED_FILE_NAME),
                Utf8Strict.encode(completedText)
            )

            outboxStore.clear()
            recoveryStore.clearAll()
            if (cacheRemindersFile.exists()) cacheRemindersFile.delete()
            if (cacheCompletedFile.exists()) cacheCompletedFile.delete()
        } else {
            remindersText = readFileUtf8OrEmpty(File(localDirectory, REMINDERS_FILE_NAME))
            completedText = readFileUtf8OrEmpty(File(localDirectory, COMPLETED_FILE_NAME))
        }

        activeBackend = localBackend
        lastSyncedAt = null
        publishStateLocked(SyncStatus.LocalOnly, emptyList(), incompleteRemoteCopy = null)

        RemindersAndCompleted(
            reminders = ReminderParser.parseReminders(from = remindersText, zone = zone),
            completed = if (completedText.isEmpty()) emptyList() else CompletedLog.entries(completedText, zone)
        )
    }

    // MARK: - Incomplete Remote Copy Resolution

    /**
     * Rewrites the folder's `reminders.tsv` from this phone's local cache after an incomplete
     * remote file was detected, backing up the folder's copy to `filesDir/Backups/` first.
     */
    suspend fun keepLocalOverIncompleteRemote(): RemindersAndCompleted = withIoLock {
        val zone = zoneProvider()
        if (!isRemoteLocked()) return@withIoLock readCachePairLocked(zone)

        val backend = activeBackend
        val localText = readFileUtf8OrEmpty(cacheRemindersFile)
        val remoteSnapshot = backend.read(REMINDERS_FILE_NAME)
        if (remoteSnapshot != null && remoteSnapshot.bytes.isNotEmpty()) {
            val remoteRaw = runCatching { Utf8Strict.decode(remoteSnapshot.bytes, REMINDERS_FILE_NAME) }.getOrNull()
            if (!remoteRaw.isNullOrEmpty()) {
                backupManager.backup(text = remoteRaw, label = "incomplete-folder", prefix = "reminders")
            } else {
                backupManager.preWriteBackup(REMINDERS_FILE_NAME, remoteSnapshot.bytes)
            }
        }

        try {
            writeExactWithRetryLocked(
                backend = backend,
                fileName = REMINDERS_FILE_NAME,
                initialExpectedVersion = remoteSnapshot?.version,
                desiredText = { localText }
            )
            recoveryStore.clearPendingPush(REMINDERS_FILE_NAME)
            val syncedAt = nowProvider()
            lastSyncedAt = syncedAt
            publishStateLocked(
                status = SyncStatus.Synced(syncedAt),
                incompleteRemoteCopy = null
            )
            readCachePairLocked(zone)
        } catch (e: UnverifiedWriteException) {
            recoveryStore.markPendingPush(REMINDERS_FILE_NAME)
            publishStateLocked(
                status = SyncStatus.Error(
                    message = e.message,
                    pendingCount = outboxStore.size() + recoveryStore.readPendingPushFiles().size
                ),
                incompleteRemoteCopy = null
            )
            readCachePairLocked(zone)
        }
    }

    /**
     * Adopts the folder's shorter `reminders.tsv` after backing up this phone's local cache to
     * `filesDir/Backups/` first.
     */
    suspend fun acceptIncompleteRemote(): RemindersAndCompleted = withIoLock {
        val zone = zoneProvider()
        if (!isRemoteLocked()) return@withIoLock readCachePairLocked(zone)

        val backend = activeBackend
        val localText = readFileUtf8OrEmpty(cacheRemindersFile)
        if (localText.isNotEmpty()) {
            backupManager.backup(text = localText, label = "device", prefix = "reminders")
        }

        val freshSnapshot = backend.read(REMINDERS_FILE_NAME)
        val adoptedText = if (freshSnapshot != null) {
            Utf8Strict.decode(freshSnapshot.bytes, REMINDERS_FILE_NAME)
        } else {
            _syncState.value.incompleteRemoteCopy?.remoteText ?: ""
        }

        writeCacheRemindersLocked(adoptedText)
        recoveryStore.clearPendingPush(REMINDERS_FILE_NAME)
        val syncedAt = nowProvider()
        lastSyncedAt = syncedAt
        publishStateLocked(
            status = SyncStatus.Synced(syncedAt),
            incompleteRemoteCopy = null
        )
        readCachePairLocked(zone)
    }

    // MARK: - Conflict Copies

    /**
     * Merges a single sync-client conflict copy into `reminders.tsv` (or `completed.tsv`) using
     * `:core` merge rules and moves the conflict copy into `Conflicts/` (never deletes it).
     */
    suspend fun mergeConflictCopy(copy: ConflictCopy): ConflictMergeResult = withIoLock {
        mergeConflictCopiesLocked(listOf(copy))
    }

    suspend fun mergeAllConflictCopies(): ConflictMergeResult = withIoLock {
        val copies = _syncState.value.conflictCopies
        mergeConflictCopiesLocked(copies)
    }

    private suspend fun mergeConflictCopiesLocked(copies: List<ConflictCopy>): ConflictMergeResult {
        if (copies.isEmpty()) return ConflictMergeResult(emptyList(), 0)
        val backend = activeBackend
        val mergedNames = mutableListOf<String>()
        var totalAdded = 0

        for (copy in copies) {
            val copySnapshot = backend.read(copy.fileName) ?: continue
            val copyText = Utf8Strict.decode(copySnapshot.bytes, copy.fileName)

            when (copy.target) {
                ConflictTarget.REMINDERS -> {
                    val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                        if (current.isNotEmpty()) {
                            backupManager.backup(text = current, label = "conflict-merge", prefix = "reminders")
                        }
                        val merged = mergeReminderTexts(folder = current, device = copyText)
                        merged.text to merged.addedFromDevice
                    }
                    totalAdded += rmw.value
                    if (isRemoteLocked()) {
                        writeCacheRemindersLocked(rmw.text)
                    }
                }

                ConflictTarget.COMPLETED -> {
                    val rmw = readModifyWriteBackendLocked(backend, COMPLETED_FILE_NAME, missingAsEmpty = true) { current ->
                        if (current.isNotEmpty()) {
                            backupManager.backup(text = current, label = "conflict-merge", prefix = "completed")
                        }
                        CompletedLog.merging(folder = current, device = copyText) to Unit
                    }
                    if (isRemoteLocked()) {
                        writeCacheCompletedLocked(rmw.text)
                    }
                }
            }

            // Only move the copy AFTER the merged primary file has been written. Never delete it.
            val moveResult = backend.moveToSubfolder(
                fileName = copy.fileName,
                subfolderName = ConflictCopyDetector.CONFLICTS_SUBFOLDER,
                destinationName = copy.fileName
            )
            when (moveResult) {
                is WriteResult.Ok -> mergedNames.add(copy.fileName)
                WriteResult.Conflict -> throw BackendException(
                    message = "Conflict while moving ${copy.fileName} to ${ConflictCopyDetector.CONFLICTS_SUBFOLDER}/",
                    isOfflineOrTransient = true
                )
                is WriteResult.Error -> throw BackendException(
                    message = moveResult.message,
                    isOfflineOrTransient = moveResult.isOfflineOrTransient,
                    isPermissionRevoked = moveResult.isPermissionRevoked,
                    cause = moveResult.cause
                )
            }
        }

        val remainingConflicts = try {
            ConflictCopyDetector.detect(backend.listNames())
        } catch (_: Throwable) {
            _syncState.value.conflictCopies.filterNot { it.fileName in mergedNames }
        }
        val syncedAt = nowProvider()
        lastSyncedAt = syncedAt
        publishStateLocked(
            status = if (isRemoteLocked()) SyncStatus.Synced(syncedAt) else SyncStatus.LocalOnly,
            conflicts = remainingConflicts
        )

        return ConflictMergeResult(mergedFiles = mergedNames, addedReminders = totalAdded)
    }

    // MARK: - Internal Execution & Outbox Replay

    private suspend fun <T> runMutationLocked(
        op: SyncOperation,
        applyRemote: suspend (FolderBackend) -> T,
        applyOfflineCache: () -> T
    ): T {
        val backend = activeBackend
        if (!isRemoteLocked()) {
            return applyRemote(backend)
        }

        // If a previous write couldn't be verified, try pushing local cache first; if that still
        // fails, apply the new mutation to local cache and keep it marked for cache push.
        if (recoveryStore.readPendingPushFiles().isNotEmpty()) {
            val pushErr = flushPendingCachePushesLocked(backend)
            if (pushErr != null) {
                val result = applyOfflineCache()
                for (touched in touchedFilesFor(op)) {
                    recoveryStore.markPendingPush(touched)
                }
                publishRecoveryFailureLocked(pushErr)
                return result
            }
        }

        // Preserve strict FIFO ordering: drain existing outbox before running a new operation.
        if (outboxStore.size() > 0) {
            val drainErr = drainOutboxLocked(backend)
            if (drainErr != null) {
                if (drainErr.isOfflineOrTransient) {
                    val result = applyOfflineCache()
                    outboxStore.enqueue(op)
                    publishStateLocked(
                        SyncStatus.PendingOffline(
                            pendingCount = outboxStore.size(),
                            lastSyncedAt = lastSyncedAt,
                            message = drainErr.message
                        )
                    )
                    return result
                } else {
                    publishErrorLocked(drainErr)
                    throw drainErr
                }
            }
        }

        return try {
            val result = applyRemote(backend)
            markSyncedAfterWriteLocked()
            result
        } catch (e: UnverifiedWriteException) {
            handleUnverifiedWriteLocked(e)
            @Suppress("UNCHECKED_CAST")
            e.resultValue as T
        } catch (e: BackendException) {
            if (e.isOfflineOrTransient) {
                val result = applyOfflineCache()
                outboxStore.enqueue(op)
                publishStateLocked(
                    SyncStatus.PendingOffline(
                        pendingCount = outboxStore.size(),
                        lastSyncedAt = lastSyncedAt,
                        message = e.message
                    )
                )
                result
            } else {
                publishErrorLocked(e)
                throw e
            }
        }
    }

    private fun touchedFilesFor(op: SyncOperation): List<String> = when (op) {
        is SyncOperation.AddReminder,
        is SyncOperation.UpdateReminder,
        is SyncOperation.SetSubtask,
        is SyncOperation.AdvanceRepeating,
        is SyncOperation.DeleteReminder,
        is SyncOperation.ReinsertReminder -> listOf(REMINDERS_FILE_NAME)

        is SyncOperation.DeleteCompleted,
        is SyncOperation.AppendCompleted,
        SyncOperation.ClearCompleted -> listOf(COMPLETED_FILE_NAME)

        is SyncOperation.CompleteKeeping,
        is SyncOperation.UndoCompleteKeepingReinsert,
        is SyncOperation.UndoCompleteKeepingReplace,
        is SyncOperation.RestoreCompleted -> listOf(REMINDERS_FILE_NAME, COMPLETED_FILE_NAME)
    }

    private fun handleUnverifiedWriteLocked(e: UnverifiedWriteException) {
        when (e.fileName) {
            REMINDERS_FILE_NAME -> writeCacheRemindersLocked(e.intendedText)
            COMPLETED_FILE_NAME -> writeCacheCompletedLocked(e.intendedText)
        }
        recoveryStore.markPendingPush(e.fileName)
        publishStateLocked(
            SyncStatus.Error(
                message = e.message,
                pendingCount = outboxStore.size() + recoveryStore.readPendingPushFiles().size
            )
        )
    }

    private fun publishRecoveryFailureLocked(e: BackendException) {
        val totalPending = outboxStore.size() + recoveryStore.readPendingPushFiles().size
        val status = when {
            e.isPermissionRevoked -> SyncStatus.Error(
                message = e.message,
                pendingCount = totalPending,
                isPermissionRevoked = true
            )
            e.isOfflineOrTransient -> SyncStatus.PendingOffline(
                pendingCount = totalPending,
                lastSyncedAt = lastSyncedAt,
                message = e.message
            )
            else -> SyncStatus.Error(
                message = e.message,
                pendingCount = totalPending,
                isPermissionRevoked = false
            )
        }
        publishStateLocked(status)
    }

    private suspend fun flushPendingCachePushesLocked(backend: FolderBackend): BackendException? {
        val pendingFiles = recoveryStore.readPendingPushFiles()
        if (pendingFiles.isEmpty()) return null

        for (fileName in pendingFiles.sorted()) {
            val cacheFile = when (fileName) {
                REMINDERS_FILE_NAME -> cacheRemindersFile
                COMPLETED_FILE_NAME -> cacheCompletedFile
                else -> {
                    recoveryStore.clearPendingPush(fileName)
                    continue
                }
            }
            val intendedText = readFileUtf8OrEmpty(cacheFile)
            val remoteSnapshot = backend.read(fileName)
            try {
                writeExactWithRetryLocked(
                    backend = backend,
                    fileName = fileName,
                    initialExpectedVersion = remoteSnapshot?.version,
                    initialPreviousBytes = remoteSnapshot?.bytes,
                    desiredText = { intendedText }
                )
                recoveryStore.clearPendingPush(fileName)
            } catch (e: BackendException) {
                return e
            }
        }
        return null
    }

    private suspend fun drainOutboxLocked(backend: FolderBackend): BackendException? {
        while (true) {
            val next = outboxStore.readAll().firstOrNull() ?: return null
            try {
                replayOperationOnBackendLocked(backend, next)
                outboxStore.dropFirst()
            } catch (e: BackendException) {
                return e
            }
        }
    }

    private suspend fun replayOperationOnBackendLocked(backend: FolderBackend, op: SyncOperation) {
        val zone = zoneProvider()
        when (op) {
            is SyncOperation.AddReminder -> {
                val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                    applyAddReminderText(op.line, current) to Unit
                }
                writeCacheRemindersLocked(rmw.text)
            }
            is SyncOperation.UpdateReminder -> {
                val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                    applyUpdateReminderText(op.id, op.line, current) to Unit
                }
                writeCacheRemindersLocked(rmw.text)
            }
            is SyncOperation.SetSubtask -> {
                val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                    val mutated = mutateReminderLine(id = op.reminderId, inText = current) { tsv ->
                        tsv.settingSubtask(id = op.subtaskId, done = op.done)
                    }
                    (mutated?.text ?: current) to Unit
                }
                writeCacheRemindersLocked(rmw.text)
            }
            is SyncOperation.AdvanceRepeating -> {
                val opZone = runCatching { ZoneId.of(op.zoneId) }.getOrDefault(zone)
                val opNow = Instant.ofEpochMilli(op.nowEpochMillis)
                val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                    val mutated = mutateReminderLine(id = op.id, inText = current) { tsv ->
                        tsv.advancedForCompletion(now = opNow, zone = opZone)?.line
                    }
                    (mutated?.text ?: current) to Unit
                }
                writeCacheRemindersLocked(rmw.text)
            }
            is SyncOperation.DeleteReminder -> {
                val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                    val removal = removeReminder(id = op.id, from = current)
                    (removal?.text ?: current) to Unit
                }
                writeCacheRemindersLocked(rmw.text)
            }
            is SyncOperation.ReinsertReminder -> {
                val rmw = readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                    reinsert(line = op.line, at = op.index, into = current) to Unit
                }
                writeCacheRemindersLocked(rmw.text)
            }
            is SyncOperation.CompleteKeeping -> {
                val opZone = runCatching { ZoneId.of(op.zoneId) }.getOrDefault(zone)
                val opNow = Instant.ofEpochMilli(op.nowEpochMillis)
                executeCompleteKeepingOnBackendLocked(backend, op.id, opNow, opZone)
            }
            is SyncOperation.UndoCompleteKeepingReinsert -> {
                executeUndoCompleteKeepingOnBackendLocked(
                    backend = backend,
                    completedLine = op.completedLine,
                    restoreAction = UndoCompleteRestoreAction.Reinsert(op.line, op.index),
                    zone = zone
                )
            }
            is SyncOperation.UndoCompleteKeepingReplace -> {
                executeUndoCompleteKeepingOnBackendLocked(
                    backend = backend,
                    completedLine = op.completedLine,
                    restoreAction = UndoCompleteRestoreAction.Replace(op.id, op.line),
                    zone = zone
                )
            }
            is SyncOperation.RestoreCompleted -> {
                executeRestoreCompletedOnBackendLocked(backend, op.exactLine, zone)
            }
            is SyncOperation.DeleteCompleted -> {
                val rmw = readModifyWriteBackendLocked(backend, COMPLETED_FILE_NAME, missingAsEmpty = true) { current ->
                    CompletedLog.removing(exactLine = op.exactLine, from = current).text to Unit
                }
                writeCacheCompletedLocked(rmw.text)
            }
            is SyncOperation.AppendCompleted -> {
                val rmw = readModifyWriteBackendLocked(backend, COMPLETED_FILE_NAME, missingAsEmpty = true) { current ->
                    CompletedLog.appending(entryLine = op.exactLine, to = current) to Unit
                }
                writeCacheCompletedLocked(rmw.text)
            }
            SyncOperation.ClearCompleted -> {
                val rmw = readModifyWriteBackendLocked(backend, COMPLETED_FILE_NAME, missingAsEmpty = true) { current ->
                    if (current.isNotEmpty()) {
                        backupManager.backup(text = current, label = "clear", prefix = "completed")
                    }
                    "" to Unit
                }
                writeCacheCompletedLocked(rmw.text)
            }
        }
    }

    private suspend fun executeCompleteKeepingOnBackendLocked(
        backend: FolderBackend,
        id: String,
        now: Instant,
        zone: ZoneId
    ): CompletedKeepingResult? {
        val initialSnapshot = backend.read(REMINDERS_FILE_NAME) ?: return null
        val initialActiveText = Utf8Strict.decode(initialSnapshot.bytes, REMINDERS_FILE_NAME)
        val targetLine = ReminderParser.splitLines(initialActiveText)
            .firstOrNull { ReminderParser.firstField(it) == id }
            ?: return null
        val targetTSV = ReminderTSVLine.parse(targetLine) ?: return null
        val entryLine = CompletedLog.entry(forLine = targetTSV, completedAt = now, zone = zone).text

        // Step 1: Append snapshot to completed.tsv FIRST (`docs/FORMAT.md` §6.2).
        val completedRmw = try {
            readModifyWriteBackendLocked(backend, COMPLETED_FILE_NAME, missingAsEmpty = true) { current ->
                val updated = CompletedLog.appending(entryLine = entryLine, to = current)
                updated to CompletedLog.entries(inText = updated, zone = zone)
            }
        } catch (e: UnverifiedWriteException) {
            if (!isRemoteLocked()) throw e
            val local = applyCompleteKeepingToCacheLocked(id, now, zone)
            recoveryStore.markPendingPush(COMPLETED_FILE_NAME)
            recoveryStore.markPendingPush(REMINDERS_FILE_NAME)
            publishStateLocked(
                SyncStatus.Error(
                    message = e.message,
                    pendingCount = outboxStore.size() + recoveryStore.readPendingPushFiles().size
                )
            )
            return local
        }

        // Step 2: Advance (repeating) or remove (non-repeating) in reminders.tsv SECOND.
        // On any error or concurrent disappearance, roll back completed.tsv.
        try {
            onBeforeCompleteKeepingActiveWrite?.invoke()

            val activeRmw = readModifyWriteBackendLocked(
                backend = backend,
                fileName = REMINDERS_FILE_NAME,
                missingAsEmpty = false
            ) { freshActive ->
                val freshMatch = ReminderParser.splitLines(freshActive)
                    .firstOrNull { ReminderParser.firstField(it) == id }
                val freshTSV = freshMatch?.let { ReminderTSVLine.parse(it) }
                    ?: return@readModifyWriteBackendLocked freshActive to null

                val advanced = freshTSV.advancedForCompletion(now = now, zone = zone)
                if (advanced != null) {
                    val mutated = mutateReminderLine(id = id, inText = freshActive) { advanced.line }
                        ?: return@readModifyWriteBackendLocked freshActive to null
                    return@readModifyWriteBackendLocked mutated.text to Pair(
                        CompletedKeepingAction.Advanced(
                            oldLine = mutated.oldLine,
                            newLine = mutated.newLine,
                            nextDue = advanced.nextDue
                        ),
                        ReminderParser.parseReminders(from = mutated.text, zone = zone)
                    )
                }

                val removal = removeReminder(id = id, from = freshActive)
                    ?: return@readModifyWriteBackendLocked freshActive to null
                removal.text to Pair(
                    CompletedKeepingAction.Removed(
                        removedLine = removal.removedLine,
                        index = removal.index
                    ),
                    ReminderParser.parseReminders(from = removal.text, zone = zone)
                )
            }

            val outcome = activeRmw.value
            if (outcome == null) {
                bestEffortRollbackCompletedOnBackendLocked(backend, entryLine)
                return null
            }

            if (isRemoteLocked()) {
                writeCacheLocked(remindersText = activeRmw.text, completedText = completedRmw.text)
            }

            return CompletedKeepingResult(
                action = outcome.first,
                completedLine = entryLine,
                reminders = outcome.second,
                completed = completedRmw.value
            )
        } catch (e: UnverifiedWriteException) {
            if (!isRemoteLocked()) throw e
            writeCacheLocked(remindersText = e.intendedText, completedText = completedRmw.text)
            recoveryStore.markPendingPush(REMINDERS_FILE_NAME)
            publishStateLocked(
                SyncStatus.Error(
                    message = e.message,
                    pendingCount = outboxStore.size() + recoveryStore.readPendingPushFiles().size
                )
            )
            @Suppress("UNCHECKED_CAST")
            val outcome = e.resultValue as Pair<CompletedKeepingAction, List<Reminder>>? ?: return null
            return CompletedKeepingResult(
                action = outcome.first,
                completedLine = entryLine,
                reminders = outcome.second,
                completed = completedRmw.value
            )
        } catch (t: Throwable) {
            val rolledBack = bestEffortRollbackCompletedOnBackendLocked(backend, entryLine)
            if (t is BackendException && t.isOfflineOrTransient && !rolledBack) {
                // Step 1 already landed on backend and rollback couldn't run; do not silently queue duplicate.
                throw BackendException(
                    message = t.message,
                    isOfflineOrTransient = false,
                    isPermissionRevoked = t.isPermissionRevoked,
                    cause = t
                )
            }
            throw t
        }
    }

    private suspend fun bestEffortRollbackCompletedOnBackendLocked(
        backend: FolderBackend,
        exactLine: String
    ): Boolean {
        return try {
            val rmw = readModifyWriteBackendLocked(backend, COMPLETED_FILE_NAME, missingAsEmpty = true) { current ->
                val removed = CompletedLog.removing(exactLine = exactLine, from = current)
                removed.text to removed.removed
            }
            if (isRemoteLocked()) {
                writeCacheCompletedLocked(rmw.text)
            }
            true
        } catch (_: Throwable) {
            false
        }
    }

    private suspend fun executeUndoCompleteKeepingOnBackendLocked(
        backend: FolderBackend,
        completedLine: String,
        restoreAction: UndoCompleteRestoreAction,
        zone: ZoneId
    ): RemindersAndCompleted {
        // Restore reminders.tsv first so the active reminder is never lost.
        val activeRmw = try {
            readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                val updated = when (restoreAction) {
                    is UndoCompleteRestoreAction.Reinsert ->
                        reinsert(line = restoreAction.line, at = restoreAction.index, into = current)
                    is UndoCompleteRestoreAction.Replace ->
                        replaceReminder(id = restoreAction.id, with = restoreAction.line, inText = current)
                            ?: appendReminder(line = restoreAction.line, to = current)
                }
                updated to ReminderParser.parseReminders(from = updated, zone = zone)
            }
        } catch (e: UnverifiedWriteException) {
            if (!isRemoteLocked()) throw e
            val local = applyUndoCompleteKeepingToCacheLocked(completedLine, restoreAction, zone)
            recoveryStore.markPendingPush(REMINDERS_FILE_NAME)
            recoveryStore.markPendingPush(COMPLETED_FILE_NAME)
            publishStateLocked(
                SyncStatus.Error(
                    message = e.message,
                    pendingCount = outboxStore.size() + recoveryStore.readPendingPushFiles().size
                )
            )
            return local
        }

        val completedRmw = try {
            readModifyWriteBackendLocked(backend, COMPLETED_FILE_NAME, missingAsEmpty = true) { current ->
                val removed = CompletedLog.removing(exactLine = completedLine, from = current)
                removed.text to if (removed.text.isEmpty()) emptyList() else CompletedLog.entries(removed.text, zone)
            }
        } catch (e: UnverifiedWriteException) {
            if (!isRemoteLocked()) throw e
            writeCacheLocked(remindersText = activeRmw.text, completedText = e.intendedText)
            recoveryStore.markPendingPush(COMPLETED_FILE_NAME)
            publishStateLocked(
                SyncStatus.Error(
                    message = e.message,
                    pendingCount = outboxStore.size() + recoveryStore.readPendingPushFiles().size
                )
            )
            return RemindersAndCompleted(
                reminders = activeRmw.value,
                completed = if (e.intendedText.isEmpty()) emptyList() else CompletedLog.entries(e.intendedText, zone)
            )
        }

        if (isRemoteLocked()) {
            writeCacheLocked(remindersText = activeRmw.text, completedText = completedRmw.text)
        }

        return RemindersAndCompleted(
            reminders = activeRmw.value,
            completed = completedRmw.value
        )
    }

    private suspend fun executeRestoreCompletedOnBackendLocked(
        backend: FolderBackend,
        exactLine: String,
        zone: ZoneId
    ): RemindersAndCompleted? {
        val entryTSV = ReminderTSVLine.parse(exactLine) ?: return null

        // Step 1: Append restored line to reminders.tsv.
        val activeRmw = try {
            readModifyWriteBackendLocked(backend, REMINDERS_FILE_NAME, missingAsEmpty = true) { current ->
                val existingIds = ReminderParser.splitLines(current)
                    .map { ReminderParser.firstField(it) }
                    .filter { it.isNotEmpty() }
                    .toSet()
                val restored = CompletedLog.restoredLine(from = entryTSV, existingIDs = existingIds)
                val updated = appendReminder(line = restored, to = current)
                updated to ReminderParser.parseReminders(from = updated, zone = zone)
            }
        } catch (e: UnverifiedWriteException) {
            if (!isRemoteLocked()) throw e
            val local = applyRestoreCompletedToCacheLocked(exactLine, zone)
            recoveryStore.markPendingPush(REMINDERS_FILE_NAME)
            recoveryStore.markPendingPush(COMPLETED_FILE_NAME)
            publishStateLocked(
                SyncStatus.Error(
                    message = e.message,
                    pendingCount = outboxStore.size() + recoveryStore.readPendingPushFiles().size
                )
            )
            return local
        }

        // Step 2: Remove entry from completed.tsv.
        val completedRmw = try {
            readModifyWriteBackendLocked(backend, COMPLETED_FILE_NAME, missingAsEmpty = true) { current ->
                val removed = CompletedLog.removing(exactLine = exactLine, from = current)
                removed.text to if (removed.text.isEmpty()) emptyList() else CompletedLog.entries(removed.text, zone)
            }
        } catch (e: UnverifiedWriteException) {
            if (!isRemoteLocked()) throw e
            writeCacheLocked(remindersText = activeRmw.text, completedText = e.intendedText)
            recoveryStore.markPendingPush(COMPLETED_FILE_NAME)
            publishStateLocked(
                SyncStatus.Error(
                    message = e.message,
                    pendingCount = outboxStore.size() + recoveryStore.readPendingPushFiles().size
                )
            )
            return RemindersAndCompleted(
                reminders = activeRmw.value,
                completed = if (e.intendedText.isEmpty()) emptyList() else CompletedLog.entries(e.intendedText, zone)
            )
        }

        if (isRemoteLocked()) {
            writeCacheLocked(remindersText = activeRmw.text, completedText = completedRmw.text)
        }

        return RemindersAndCompleted(
            reminders = activeRmw.value,
            completed = completedRmw.value
        )
    }

    private fun applyCompleteKeepingToCacheLocked(
        id: String,
        now: Instant,
        zone: ZoneId
    ): CompletedKeepingResult? {
        val currentActive = readFileUtf8OrEmpty(cacheRemindersFile)
        val targetLine = ReminderParser.splitLines(currentActive)
            .firstOrNull { ReminderParser.firstField(it) == id }
            ?: return null
        val targetTSV = ReminderTSVLine.parse(targetLine) ?: return null
        val entryLine = CompletedLog.entry(forLine = targetTSV, completedAt = now, zone = zone).text

        val currentCompleted = readFileUtf8OrEmpty(cacheCompletedFile)
        val updatedCompletedText = CompletedLog.appending(entryLine = entryLine, to = currentCompleted)

        val advanced = targetTSV.advancedForCompletion(now = now, zone = zone)
        if (advanced != null) {
            val mutated = mutateReminderLine(id = id, inText = currentActive) { advanced.line } ?: return null
            writeCacheLocked(remindersText = mutated.text, completedText = updatedCompletedText)
            return CompletedKeepingResult(
                action = CompletedKeepingAction.Advanced(
                    oldLine = mutated.oldLine,
                    newLine = mutated.newLine,
                    nextDue = advanced.nextDue
                ),
                completedLine = entryLine,
                reminders = ReminderParser.parseReminders(from = mutated.text, zone = zone),
                completed = CompletedLog.entries(inText = updatedCompletedText, zone = zone)
            )
        }

        val removal = removeReminder(id = id, from = currentActive) ?: return null
        writeCacheLocked(remindersText = removal.text, completedText = updatedCompletedText)
        return CompletedKeepingResult(
            action = CompletedKeepingAction.Removed(
                removedLine = removal.removedLine,
                index = removal.index
            ),
            completedLine = entryLine,
            reminders = ReminderParser.parseReminders(from = removal.text, zone = zone),
            completed = CompletedLog.entries(inText = updatedCompletedText, zone = zone)
        )
    }

    private fun applyUndoCompleteKeepingToCacheLocked(
        completedLine: String,
        restoreAction: UndoCompleteRestoreAction,
        zone: ZoneId
    ): RemindersAndCompleted {
        val currentActive = readFileUtf8OrEmpty(cacheRemindersFile)
        val updatedActive = when (restoreAction) {
            is UndoCompleteRestoreAction.Reinsert ->
                reinsert(line = restoreAction.line, at = restoreAction.index, into = currentActive)
            is UndoCompleteRestoreAction.Replace ->
                replaceReminder(id = restoreAction.id, with = restoreAction.line, inText = currentActive)
                    ?: appendReminder(line = restoreAction.line, to = currentActive)
        }
        val currentCompleted = readFileUtf8OrEmpty(cacheCompletedFile)
        val removed = CompletedLog.removing(exactLine = completedLine, from = currentCompleted)
        writeCacheLocked(remindersText = updatedActive, completedText = removed.text)
        return RemindersAndCompleted(
            reminders = ReminderParser.parseReminders(from = updatedActive, zone = zone),
            completed = if (removed.text.isEmpty()) emptyList() else CompletedLog.entries(removed.text, zone)
        )
    }

    private fun applyRestoreCompletedToCacheLocked(
        exactLine: String,
        zone: ZoneId
    ): RemindersAndCompleted? {
        val entryTSV = ReminderTSVLine.parse(exactLine) ?: return null
        val currentActive = readFileUtf8OrEmpty(cacheRemindersFile)
        val existingIds = ReminderParser.splitLines(currentActive)
            .map { ReminderParser.firstField(it) }
            .filter { it.isNotEmpty() }
            .toSet()
        val restored = CompletedLog.restoredLine(from = entryTSV, existingIDs = existingIds)
        val updatedActive = appendReminder(line = restored, to = currentActive)
        val currentCompleted = readFileUtf8OrEmpty(cacheCompletedFile)
        val removed = CompletedLog.removing(exactLine = exactLine, from = currentCompleted)
        writeCacheLocked(remindersText = updatedActive, completedText = removed.text)
        return RemindersAndCompleted(
            reminders = ReminderParser.parseReminders(from = updatedActive, zone = zone),
            completed = if (removed.text.isEmpty()) emptyList() else CompletedLog.entries(removed.text, zone)
        )
    }

    // MARK: - Core Read-Modify-Write with Bounded Conflict Retries

    private data class RmwResult<T>(
        val text: String,
        val version: String?,
        val value: T
    )

    private suspend fun <T> readModifyWriteBackendLocked(
        backend: FolderBackend,
        fileName: String,
        missingAsEmpty: Boolean,
        transform: (String) -> Pair<String, T>
    ): RmwResult<T> {
        repeat(maxConflictRetries) {
            val snapshot = backend.read(fileName)
            if (snapshot == null && !missingAsEmpty) {
                throw BackendException(
                    message = "No $fileName in ${backend.displayName}",
                    isOfflineOrTransient = false
                )
            }
            val currentText = if (snapshot != null) {
                Utf8Strict.decode(snapshot.bytes, fileName)
            } else {
                ""
            }
            val (newText, value) = transform(currentText)
            if (snapshot != null && newText == currentText) {
                return RmwResult(text = currentText, version = snapshot.version, value = value)
            }
            if (snapshot == null && newText.isEmpty() && fileName == COMPLETED_FILE_NAME) {
                return RmwResult(text = "", version = null, value = value)
            }

            val intendedBytes = Utf8Strict.encode(newText)
            val result = writeVerifiedBackendLocked(
                backend = backend,
                fileName = fileName,
                bytes = intendedBytes,
                expectedVersion = snapshot?.version,
                previousBytes = snapshot?.bytes
            )
            when (result) {
                is WriteResult.Ok -> return RmwResult(
                    text = newText,
                    version = result.newVersion,
                    value = value
                )
                WriteResult.Conflict -> {
                    // Re-read fresh and re-apply transform on the next iteration.
                }
                is WriteResult.Error -> {
                    if (result.isUnverifiedWrite) {
                        throw UnverifiedWriteException(
                            fileName = fileName,
                            intendedText = newText,
                            resultValue = value,
                            message = result.message
                        )
                    }
                    throw BackendException(
                        message = result.message,
                        isOfflineOrTransient = result.isOfflineOrTransient,
                        isPermissionRevoked = result.isPermissionRevoked,
                        cause = result.cause
                    )
                }
            }
        }
        throw BackendException(
            message = "Could not save $fileName after $maxConflictRetries sync conflicts. Try again.",
            isOfflineOrTransient = true
        )
    }

    private suspend fun writeVerifiedBackendLocked(
        backend: FolderBackend,
        fileName: String,
        bytes: ByteArray,
        expectedVersion: String?,
        previousBytes: ByteArray?
    ): WriteResult {
        val isRemote = backend.providerKind != SyncProviderKind.LOCAL
        if (isRemote && !backend.handlesPreWriteBackup && previousBytes != null && previousBytes.isNotEmpty()) {
            backupManager.preWriteBackup(fileName, previousBytes)
        }

        val firstWrite = backend.write(fileName, bytes, expectedVersion)
        if (firstWrite !is WriteResult.Ok || !isRemote || backend.handlesWriteVerification) {
            return firstWrite
        }

        // Verify by reading back; if mismatched or unreadable, rewrite once from memory.
        val verify1 = runCatching { backend.read(fileName) }.getOrNull()
        if (verify1 != null && verify1.bytes.contentEquals(bytes)) {
            return firstWrite
        }

        val retryExpectedVersion = verify1?.version ?: firstWrite.newVersion
        val retryWrite = backend.write(fileName, bytes, retryExpectedVersion)
        if (retryWrite is WriteResult.Ok) {
            val verify2 = runCatching { backend.read(fileName) }.getOrNull()
            if (verify2 != null && verify2.bytes.contentEquals(bytes)) {
                return retryWrite
            }
        }

        return WriteResult.Error(
            message = SafTreeBackend.unverifiedWriteMessage(backend.displayName),
            isOfflineOrTransient = false,
            isUnverifiedWrite = true
        )
    }

    private suspend fun writeExactWithRetryLocked(
        backend: FolderBackend,
        fileName: String,
        initialExpectedVersion: String?,
        initialPreviousBytes: ByteArray? = null,
        desiredText: () -> String
    ) {
        var expected = initialExpectedVersion
        var previousBytes = initialPreviousBytes
        repeat(maxConflictRetries) {
            val text = desiredText()
            val intendedBytes = Utf8Strict.encode(text)
            val result = writeVerifiedBackendLocked(
                backend = backend,
                fileName = fileName,
                bytes = intendedBytes,
                expectedVersion = expected,
                previousBytes = previousBytes
            )
            when (result) {
                is WriteResult.Ok -> return
                WriteResult.Conflict -> {
                    val fresh = backend.read(fileName)
                    expected = fresh?.version
                    previousBytes = fresh?.bytes
                }
                is WriteResult.Error -> {
                    if (result.isUnverifiedWrite) {
                        throw UnverifiedWriteException(
                            fileName = fileName,
                            intendedText = text,
                            resultValue = Unit,
                            message = result.message
                        )
                    }
                    throw BackendException(
                        message = result.message,
                        isOfflineOrTransient = result.isOfflineOrTransient,
                        isPermissionRevoked = result.isPermissionRevoked,
                        cause = result.cause
                    )
                }
            }
        }
        throw BackendException(
            message = "Could not write $fileName after $maxConflictRetries conflicts.",
            isOfflineOrTransient = true
        )
    }

    private suspend fun mergeCompletedIfNeededLocked(
        candidate: FolderBackend,
        folderCompletedText: String,
        folderCompletedVersion: String?,
        deviceCompletedText: String
    ): String {
        if (deviceCompletedText.isEmpty()) return folderCompletedText
        val mergedCompleted = CompletedLog.merging(folder = folderCompletedText, device = deviceCompletedText)
        if (mergedCompleted == folderCompletedText) return folderCompletedText
        if (folderCompletedText.isNotEmpty()) {
            backupManager.backup(text = folderCompletedText, label = "folder", prefix = "completed")
        }
        writeExactWithRetryLocked(
            backend = candidate,
            fileName = COMPLETED_FILE_NAME,
            initialExpectedVersion = folderCompletedVersion,
            desiredText = { mergedCompleted }
        )
        return mergedCompleted
    }

    private suspend fun activateConnectedBackendLocked(
        candidate: FolderBackend,
        remindersText: String,
        completedText: String
    ) {
        outboxStore.clear()
        recoveryStore.clearAll()
        writeCacheLocked(remindersText = remindersText, completedText = completedText)
        activeBackend = candidate
        val conflicts = try {
            ConflictCopyDetector.detect(candidate.listNames())
        } catch (_: Throwable) {
            emptyList()
        }
        val syncedAt = nowProvider()
        lastSyncedAt = syncedAt
        publishStateLocked(SyncStatus.Synced(syncedAt), conflicts, incompleteRemoteCopy = null)
    }

    private suspend fun readCurrentDeviceTextLocked(fileName: String): String {
        if (!isRemoteLocked()) {
            return readFileUtf8OrEmpty(File(localDirectory, fileName))
        }
        if (outboxStore.size() > 0) {
            return readFileUtf8OrEmpty(File(cacheDirectory, fileName))
        }
        return try {
            activeBackend.read(fileName)?.let { Utf8Strict.decode(it.bytes, fileName) }
                ?: readFileUtf8OrEmpty(File(cacheDirectory, fileName))
        } catch (_: Throwable) {
            readFileUtf8OrEmpty(File(cacheDirectory, fileName))
        }
    }

    private suspend fun readBackendTextOrEmptyLocked(backend: FolderBackend, fileName: String): String {
        val snapshot = backend.read(fileName) ?: return ""
        return Utf8Strict.decode(snapshot.bytes, fileName)
    }

    // MARK: - Text Helpers

    private fun applyAddReminderText(line: String, currentText: String): String {
        val existingLines = ReminderParser.splitLines(currentText)
        val existingIds = existingLines
            .map { ReminderParser.firstField(it) }
            .filter { it.isNotEmpty() }
            .toSet()

        var lineToAppend = line
        val fields = line.split('\t')
        val currentId = fields.firstOrNull()
        if (!currentId.isNullOrEmpty() && currentId in existingIds) {
            val title = if (fields.size >= 3) fields[2] else ""
            val newId = ReminderLine.makeID(title = title, existingIDs = existingIds)
            val updatedFields = fields.toMutableList()
            updatedFields[0] = newId
            lineToAppend = updatedFields.joinToString("\t")
        }
        return appendReminder(line = lineToAppend, to = currentText)
    }

    private fun applyUpdateReminderText(id: String, line: String, currentText: String): String {
        return replaceReminder(id = id, with = line, inText = currentText)
            ?: appendReminder(line = line, to = currentText)
    }

    // MARK: - Cache & State Helpers

    private fun isRemoteLocked(): Boolean = activeBackend.providerKind != SyncProviderKind.LOCAL

    private fun readFileUtf8OrEmpty(file: File): String {
        if (!file.exists() || !file.isFile) return ""
        return Utf8Strict.decode(file.readBytes(), file.name)
    }

    private fun readCachePairLocked(zone: ZoneId): RemindersAndCompleted {
        val remindersText = readFileUtf8OrEmpty(cacheRemindersFile)
        val completedText = readFileUtf8OrEmpty(cacheCompletedFile)
        return RemindersAndCompleted(
            reminders = ReminderParser.parseReminders(from = remindersText, zone = zone),
            completed = if (completedText.isEmpty()) emptyList() else CompletedLog.entries(completedText, zone)
        )
    }

    private fun writeCacheRemindersLocked(remindersText: String) {
        if (!isRemoteLocked()) return
        LocalAppBackend.atomicWriteBytes(cacheRemindersFile, Utf8Strict.encode(remindersText))
    }

    private fun writeCacheCompletedLocked(completedText: String) {
        if (!isRemoteLocked()) return
        LocalAppBackend.atomicWriteBytes(cacheCompletedFile, Utf8Strict.encode(completedText))
    }

    private fun writeCacheLocked(remindersText: String, completedText: String) {
        LocalAppBackend.atomicWriteBytes(cacheRemindersFile, Utf8Strict.encode(remindersText))
        LocalAppBackend.atomicWriteBytes(cacheCompletedFile, Utf8Strict.encode(completedText))
    }

    private suspend fun markSyncedAfterWriteLocked() {
        val syncedAt = nowProvider()
        lastSyncedAt = syncedAt
        val conflicts = try {
            ConflictCopyDetector.detect(activeBackend.listNames())
        } catch (_: Throwable) {
            _syncState.value.conflictCopies
        }
        publishStateLocked(SyncStatus.Synced(syncedAt), conflicts)
    }

    private fun publishErrorLocked(e: BackendException) {
        publishStateLocked(
            SyncStatus.Error(
                message = e.message,
                pendingCount = outboxStore.size(),
                isPermissionRevoked = e.isPermissionRevoked
            )
        )
    }

    private fun publishStateLocked(
        status: SyncStatus,
        conflicts: List<ConflictCopy> = _syncState.value.conflictCopies,
        incompleteRemoteCopy: IncompleteRemoteCopy? = _syncState.value.incompleteRemoteCopy
    ) {
        val backend = activeBackend
        _syncState.value = SyncState(
            providerKind = backend.providerKind,
            folderName = if (backend.providerKind == SyncProviderKind.LOCAL) null else backend.displayName,
            status = status,
            conflictCopies = if (backend.providerKind == SyncProviderKind.LOCAL) emptyList() else conflicts,
            incompleteRemoteCopy = if (backend.providerKind == SyncProviderKind.LOCAL) null else incompleteRemoteCopy
        )
    }

    private suspend fun <T> withIoLock(block: suspend () -> T): T = withContext(ioDispatcher) {
        mutex.withLock {
            block()
        }
    }
}
