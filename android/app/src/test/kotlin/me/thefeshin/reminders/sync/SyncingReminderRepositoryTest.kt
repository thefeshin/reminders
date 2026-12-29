package me.thefeshin.reminders.sync

import androidx.work.NetworkType
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import me.thefeshin.reminders.alerts.AlertProfile
import me.thefeshin.reminders.alerts.AlertSound
import me.thefeshin.reminders.alerts.AlertStyle
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.core.ReminderLine
import me.thefeshin.reminders.core.ReminderMeta
import me.thefeshin.reminders.core.RepeatRule
import me.thefeshin.reminders.core.RepeatUnit
import me.thefeshin.reminders.core.Subtask
import me.thefeshin.reminders.data.AlertScheduler
import me.thefeshin.reminders.data.AppAppearance
import me.thefeshin.reminders.data.AppSettings
import me.thefeshin.reminders.data.CompletedKeepingAction
import me.thefeshin.reminders.data.SettingsRepository
import me.thefeshin.reminders.data.SwipeAction
import me.thefeshin.reminders.ui.RemindersViewModel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.time.Instant
import java.time.ZoneOffset

@OptIn(ExperimentalCoroutinesApi::class)
class SyncingReminderRepositoryTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private val utc = ZoneOffset.UTC
    private val fixedNow = Instant.parse("2026-12-28T12:04:00Z")

    private fun createRepo(
        backend: FolderBackend? = null,
        localDir: File = tempFolder.newFolder("local"),
        now: () -> Instant = { fixedNow },
        dispatcher: kotlinx.coroutines.CoroutineDispatcher,
        maxRetries: Int = 6
    ): SyncingReminderRepository {
        val backupsDir = File(localDir, BackupManager.DEFAULT_DIR_NAME)
        return SyncingReminderRepository(
            localDirectory = localDir,
            cacheDirectory = File(localDir, "sync-cache"),
            backupManager = BackupManager(backupsDir, nowProvider = now, zoneProvider = { utc }),
            initialBackend = backend,
            maxConflictRetries = maxRetries,
            zoneProvider = { utc },
            nowProvider = now,
            ioDispatcher = dispatcher
        )
    }

    @Test
    fun conflictReappliesMutationWithoutBlindOverwrite() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val backend = FakeFolderBackend(displayName = "Work")
        backend.putText(
            "reminders.tsv",
            "a-111111\t2026-12-28 09:00\tAlpha\n"
        )
        val repo = createRepo(backend = backend, dispatcher = dispatcher)
        repo.sync()

        // Inject a concurrent external edit on the first write attempt so expectedVersion mismatches.
        var injected = false
        backend.writeInterceptor = { name, _, _ ->
            if (name == "reminders.tsv" && !injected) {
                injected = true
                backend.putText(
                    "reminders.tsv",
                    "a-111111\t2026-12-28 09:00\tAlpha\n" +
                        "remote-999999\t2026-12-28 10:00\tAdded on Mac\n"
                )
                WriteResult.Conflict
            } else {
                null
            }
        }

        val updated = repo.addReminder("phone-222222\t2026-12-28 11:00\tAdded on Android")

        // Both the concurrent Mac reminder and the Android reminder must be present!
        assertEquals(3, updated.size)
        val ids = updated.map { it.id }.toSet()
        assertTrue("a-111111" in ids)
        assertTrue("remote-999999" in ids)
        assertTrue("phone-222222" in ids)
        assertTrue(injected)
        assertEquals(1, backend.writeCounts["reminders.tsv"])
        assertTrue(repo.syncState.value.status is SyncStatus.Synced)
    }

    @Test
    fun slowWriteAndConflictReapplyPreservesSubtaskEdits() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val backend = FakeFolderBackend(displayName = "Work")
        backend.writeDelayMs = 25L
        val line = ReminderLine.make(
            id = "task-111111",
            dueRaw = "2026-12-28 09:00",
            title = "Release",
            meta = ReminderMeta(
                subtasks = listOf(
                    Subtask("s1aaaa", "Build", false),
                    Subtask("s2bbbb", "Ship", false)
                )
            )
        )
        backend.putText("reminders.tsv", "$line\n")
        val repo = createRepo(backend = backend, dispatcher = dispatcher)
        repo.sync()

        // External edit marks s1aaaa done while Android tries to mark s2bbbb done.
        var simulatedConflict = false
        backend.writeInterceptor = { name, _, _ ->
            if (name == "reminders.tsv" && !simulatedConflict) {
                simulatedConflict = true
                val otherEdited = ReminderLine.make(
                    id = "task-111111",
                    dueRaw = "2026-12-28 09:00",
                    title = "Release",
                    meta = ReminderMeta(
                        subtasks = listOf(
                            Subtask("s1aaaa", "Build", true),
                            Subtask("s2bbbb", "Ship", false)
                        )
                    )
                )
                backend.putText("reminders.tsv", "$otherEdited\n")
                WriteResult.Conflict
            } else {
                null
            }
        }

        val result = repo.setSubtask("task-111111", "s2bbbb", true)
        assertNotNull(result)
        val subtasks = result!!.reminders.first().subtasks
        assertTrue("Concurrent Mac subtask toggle must be preserved", subtasks[0].done)
        assertTrue("Android subtask toggle must be re-applied", subtasks[1].done)
    }

    @Test
    fun offlineOutboxQueuesMutationsAndReplaysStrictlyInFifoOrder() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val backend = FakeFolderBackend(displayName = "Nextcloud")
        backend.putText("reminders.tsv", "base-111111\t2026-12-28 09:00\tBase task\n")
        val repo = createRepo(backend = backend, dispatcher = dispatcher)
        repo.sync()

        // Go offline and perform an ordered sequence of mutations:
        // 1) Add item B
        // 2) Update item B title
        // 3) Add item C
        // 4) Delete item base-111111
        backend.offline = true

        val afterAddB = repo.addReminder("b-222222\t2026-12-28 10:00\tDraft B")
        assertEquals(2, afterAddB.size)
        val status1 = repo.syncState.value.status
        assertTrue(status1 is SyncStatus.PendingOffline)
        assertEquals(1, (status1 as SyncStatus.PendingOffline).pendingCount)

        val afterUpdateB = repo.updateReminder("b-222222", "b-222222\t2026-12-28 10:30\tFinal B")
        assertEquals("Final B", afterUpdateB.first { it.id == "b-222222" }.title)

        repo.addReminder("c-333333\t2026-12-28 11:00\tItem C")
        repo.deleteReminder("base-111111")

        val status4 = repo.syncState.value.status as SyncStatus.PendingOffline
        assertEquals(4, status4.pendingCount)

        // Alerts / cache reads must reflect all offline changes immediately.
        val cached = repo.loadCachedReminders()
        assertEquals(listOf("b-222222", "c-333333"), cached.map { it.id })
        assertEquals("Final B", cached.first { it.id == "b-222222" }.title)

        // Meanwhile, another device added a reminder on the backend while we were offline.
        backend.offline = false
        backend.putText(
            "reminders.tsv",
            "base-111111\t2026-12-28 09:00\tBase task\n" +
                "mac-444444\t2026-12-28 09:30\tFrom Mac\n"
        )

        // Sync back online: outbox replays in exact FIFO order on top of fresh remote state.
        val synced = repo.sync()
        assertTrue(repo.syncState.value.status is SyncStatus.Synced)
        assertEquals(listOf("mac-444444", "b-222222", "c-333333"), synced.reminders.map { it.id })
        assertEquals("Final B", synced.reminders.first { it.id == "b-222222" }.title)
        assertEquals("2026-12-28 10:30", synced.reminders.first { it.id == "b-222222" }.dueRaw)
        assertFalse(backend.getText("reminders.tsv")!!.contains("base-111111"))
    }

    @Test
    fun keepCompletedWritesCompletedFirstAndRollsBackOnActiveWriteFailure() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val backend = FakeFolderBackend(displayName = "Work")
        backend.putText("reminders.tsv", "task-111111\t2026-12-28 09:00\tSubmit report\n")
        val repo = createRepo(backend = backend, dispatcher = dispatcher)
        repo.sync()

        // Fail Step 2 (writing reminders.tsv) with a non-transient error after Step 1 (completed.tsv) succeeds.
        backend.writeInterceptor = { name, _, _ ->
            if (name == "reminders.tsv") {
                WriteResult.Error("Simulated storage error", isOfflineOrTransient = false)
            } else {
                null
            }
        }

        var thrown: BackendException? = null
        try {
            repo.completeKeeping("task-111111", now = fixedNow)
        } catch (e: BackendException) {
            thrown = e
        }

        assertNotNull(thrown)
        // Step 1 wrote completed.tsv first, then rollback removed it.
        assertEquals(2, backend.writeCounts["completed.tsv"])
        assertEquals("", backend.getText("completed.tsv"))
        // reminders.tsv still contains the uncompleted reminder.
        assertTrue(backend.getText("reminders.tsv")!!.contains("task-111111"))
    }

    @Test
    fun keepCompletedRollsBackWhenReminderDisappearsConcurrently() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val backend = FakeFolderBackend(displayName = "Work")
        backend.putText("reminders.tsv", "task-111111\t2026-12-28 09:00\tVanishing task\n")
        val repo = createRepo(backend = backend, dispatcher = dispatcher)
        repo.sync()

        repo.onBeforeCompleteKeepingActiveWrite = {
            backend.putText("reminders.tsv", "")
        }

        val result = repo.completeKeeping("task-111111", now = fixedNow)
        assertNull(result)
        assertEquals("", backend.getText("completed.tsv"))
    }

    @Test
    fun keepCompletedRepeatingWritesCompletedFirstThenAdvancesActive() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val backend = FakeFolderBackend(displayName = "Work")
        val line = ReminderLine.make(
            id = "standup-111111",
            dueRaw = "2026-12-28 09:00",
            title = "Stand-up",
            meta = ReminderMeta(
                repeatRule = RepeatRule(RepeatUnit.DAY, 1),
                subtasks = listOf(Subtask("s1aaaa", "Prep", true))
            )
        )
        backend.putText("reminders.tsv", "$line\n")
        val repo = createRepo(backend = backend, dispatcher = dispatcher)
        repo.sync()

        val result = repo.completeKeeping("standup-111111", now = fixedNow)
        assertNotNull(result)
        assertTrue(result!!.action is CompletedKeepingAction.Advanced)
        assertEquals("2026-12-29 09:00", result.reminders.first().dueRaw)
        assertFalse(result.reminders.first().subtasks.first().done)
        assertEquals(1, result.completed.size)
        assertTrue(result.completed.first().subtasks.first().done)
        // Verify write order: completed.tsv written BEFORE reminders.tsv
        assertTrue(backend.writeHistory[0].startsWith("completed.tsv:"))
        assertTrue(backend.writeHistory[1].startsWith("reminders.tsv:"))
    }

    @Test
    fun connectFlowCopiesDeviceFilesIntoEmptyFolder() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val localDir = tempFolder.newFolder("local-empty-target")
        val repo = createRepo(localDir = localDir, dispatcher = dispatcher)
        repo.addReminder("phone-111111\t2026-12-28 14:00\tPhone task")

        val candidate = FakeFolderBackend(displayName = "EmptyFolder")
        val inspection = repo.inspectAndConnect(candidate)

        assertTrue(inspection is ConnectInspection.ConnectedDirectly)
        assertTrue((inspection as ConnectInspection.ConnectedDirectly).copiedFromDevice)
        assertTrue(candidate.getText("reminders.tsv")!!.contains("phone-111111"))
        assertEquals(SyncProviderKind.DEVICE_FOLDER, repo.syncState.value.providerKind)
        assertEquals("EmptyFolder", repo.syncState.value.folderName)
    }

    @Test
    fun connectFlowUsesFolderWhenPhoneIsEmpty() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val localDir = tempFolder.newFolder("local-empty-phone")
        val repo = createRepo(localDir = localDir, dispatcher = dispatcher)

        val candidate = FakeFolderBackend(displayName = "MacFolder")
        candidate.putText("reminders.tsv", "mac-111111\t2026-12-28 15:00\tFrom Mac\n")

        val inspection = repo.inspectAndConnect(candidate)
        assertTrue(inspection is ConnectInspection.ConnectedDirectly)
        assertFalse((inspection as ConnectInspection.ConnectedDirectly).copiedFromDevice)
        assertEquals(listOf("mac-111111"), repo.loadCachedReminders().map { it.id })
    }

    @Test
    fun connectFlowMergeDecisionsAndBackupsInFilesDirBackups() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)

        // 1) MERGE: keeps both sides and backs up overwritten folder copy
        run {
            val localDir = tempFolder.newFolder("connect-merge")
            val repo = createRepo(localDir = localDir, dispatcher = dispatcher)
            repo.addReminder("phone-111111\t2026-12-28 10:00\tPhone task")

            val candidate = FakeFolderBackend(displayName = "Shared")
            candidate.putText("reminders.tsv", "folder-222222\t2026-12-28 11:00\tFolder task\n")

            val inspection = repo.inspectAndConnect(candidate)
            assertTrue(inspection is ConnectInspection.NeedsMergeDecision)
            val pending = (inspection as ConnectInspection.NeedsMergeDecision).pending
            assertEquals(1, pending.folderCount)
            assertEquals(1, pending.deviceCount)
            assertEquals(2, pending.mergedCount)

            val result = repo.resolvePendingMerge(candidate, pending, FolderMergeChoice.MERGE)
            assertEquals(2, result.reminders.size)
            assertTrue(candidate.getText("reminders.tsv")!!.contains("phone-111111"))
            assertTrue(candidate.getText("reminders.tsv")!!.contains("folder-222222"))

            val backups = File(localDir, "Backups").listFiles { f -> f.isFile }.orEmpty()
            assertEquals(1, backups.size)
            assertTrue(backups.first().name.startsWith("reminders-folder-"))
            assertTrue(backups.first().readText().contains("folder-222222"))
        }

        // 2) USE_FOLDER: backs up phone copy and keeps folder untouched
        run {
            val localDir = tempFolder.newFolder("connect-use-folder")
            val repo = createRepo(localDir = localDir, dispatcher = dispatcher)
            repo.addReminder("phone-111111\t2026-12-28 10:00\tPhone task")

            val candidate = FakeFolderBackend(displayName = "Shared")
            candidate.putText("reminders.tsv", "folder-222222\t2026-12-28 11:00\tFolder task\n")

            val pending = (repo.inspectAndConnect(candidate) as ConnectInspection.NeedsMergeDecision).pending
            val result = repo.resolvePendingMerge(candidate, pending, FolderMergeChoice.USE_FOLDER)
            assertEquals(listOf("folder-222222"), result.reminders.map { it.id })

            val backups = File(localDir, "Backups").listFiles().orEmpty()
            assertEquals(1, backups.size)
            assertTrue(backups.first().name.startsWith("reminders-device-"))
            assertTrue(backups.first().readText().contains("phone-111111"))
        }

        // 3) USE_DEVICE: backs up folder copy and writes phone copy into folder
        run {
            val localDir = tempFolder.newFolder("connect-use-device")
            val repo = createRepo(localDir = localDir, dispatcher = dispatcher)
            repo.addReminder("phone-111111\t2026-12-28 10:00\tPhone task")

            val candidate = FakeFolderBackend(displayName = "Shared")
            candidate.putText("reminders.tsv", "folder-222222\t2026-12-28 11:00\tFolder task\n")

            val pending = (repo.inspectAndConnect(candidate) as ConnectInspection.NeedsMergeDecision).pending
            val result = repo.resolvePendingMerge(candidate, pending, FolderMergeChoice.USE_DEVICE)
            assertEquals(listOf("phone-111111"), result.reminders.map { it.id })
            assertTrue(candidate.getText("reminders.tsv")!!.contains("phone-111111"))
            assertFalse(candidate.getText("reminders.tsv")!!.contains("folder-222222"))

            val backups = File(localDir, "Backups").listFiles { f -> f.isFile }.orEmpty()
            assertEquals(1, backups.size)
            assertTrue(backups.first().name.startsWith("reminders-folder-"))
            assertTrue(backups.first().readText().contains("folder-222222"))
        }
    }

    @Test
    fun backupManagerRetainsLastTenFilesPerPrefix() {
        val dir = File(tempFolder.newFolder("backups-prune"), "Backups")
        var seconds = 0L
        val manager = BackupManager(
            backupsDirectory = dir,
            maxBackups = 10,
            nowProvider = { fixedNow.plusSeconds(seconds++) },
            zoneProvider = { utc }
        )

        repeat(13) { idx ->
            manager.backup("line-$idx\tsomeday\tTask $idx\n", label = "folder", prefix = "reminders")
        }

        val files = dir.listFiles { f -> f.name.startsWith("reminders-") && f.extension == "tsv" }.orEmpty()
        assertEquals(10, files.size)
    }

    @Test
    fun stopSyncingKeepsLocalCopyAndDoesNotModifyFolder() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val localDir = tempFolder.newFolder("stop-sync")
        val backend = FakeFolderBackend(displayName = "Shared")
        backend.putText("reminders.tsv", "shared-111111\t2026-12-28 12:00\tShared item\n")
        val repo = createRepo(backend = backend, localDir = localDir, dispatcher = dispatcher)
        repo.sync()

        val result = repo.stopSyncing()
        assertEquals(listOf("shared-111111"), result.reminders.map { it.id })
        assertTrue(repo.syncState.value.isLocal)
        assertEquals(SyncStatus.LocalOnly, repo.syncState.value.status)

        // Local file contains the copy; folder still intact; new local edits don't touch old backend.
        assertTrue(File(localDir, "reminders.tsv").readText().contains("shared-111111"))
        repo.addReminder("local-only-222222\tsomeday\tLocal only")
        assertFalse(backend.getText("reminders.tsv")!!.contains("local-only-222222"))
    }

    @Test
    fun conflictCopyDetectionAndMergeMovesCopyToConflictsSubfolder() = runTest {
        val detected = ConflictCopyDetector.detect(
            listOf(
                "reminders.tsv",
                "completed.tsv",
                "reminders (1).tsv",
                "reminders-DESKTOP-WIN11.tsv",
                "reminders.conflict-20261228.tsv",
                "reminders.sync-conflict-20261228-101010-ABCDEF.tsv",
                "notes.txt"
            )
        )
        assertEquals(
            listOf(
                "reminders (1).tsv",
                "reminders-DESKTOP-WIN11.tsv",
                "reminders.conflict-20261228.tsv",
                "reminders.sync-conflict-20261228-101010-ABCDEF.tsv"
            ),
            detected.map { it.fileName }
        )

        val dispatcher = StandardTestDispatcher(testScheduler)
        val backend = FakeFolderBackend(displayName = "Syncthing")
        backend.putText(
            "reminders.tsv",
            "shared-111111\t2026-12-28 09:00\tShared on main\n"
        )
        backend.putText(
            "reminders (1).tsv",
            "shared-111111\t2026-12-28 09:00\tShared on main\n" +
                "extra-222222\t2026-12-28 16:00\tCreated on laptop\n"
        )

        val repo = createRepo(backend = backend, dispatcher = dispatcher)
        repo.sync()

        assertEquals(1, repo.syncState.value.conflictCopies.size)
        assertEquals("reminders (1).tsv", repo.syncState.value.conflictCopies.first().fileName)

        val mergeResult = repo.mergeAllConflictCopies()
        assertEquals(listOf("reminders (1).tsv"), mergeResult.mergedFiles)
        assertEquals(1, mergeResult.addedReminders)

        // Merged reminder is in reminders.tsv; conflict copy was MOVED (not deleted) to Conflicts/.
        val mainText = backend.getText("reminders.tsv")!!
        assertTrue(mainText.contains("shared-111111"))
        assertTrue(mainText.contains("extra-222222"))
        assertNull(backend.getText("reminders (1).tsv"))
        val archivedCopy = backend.getSubfolderText("Conflicts", "reminders (1).tsv")
        assertNotNull("Conflict copy must be preserved in Conflicts/", archivedCopy)
        assertTrue(archivedCopy!!.contains("extra-222222"))
        assertTrue(repo.syncState.value.conflictCopies.isEmpty())
    }

    @Test
    fun workManagerConstraintsRequireNetworkOnlyForRemoteCloudProviders() {
        val safRequest = AndroidSyncWorkScheduler.buildPeriodicRequest(SyncProviderKind.DEVICE_FOLDER)
        assertEquals(NetworkType.NOT_REQUIRED, safRequest.workSpec.constraints.requiredNetworkType)

        val oneDriveRequest = AndroidSyncWorkScheduler.buildPeriodicRequest(SyncProviderKind.ONEDRIVE)
        assertEquals(NetworkType.CONNECTED, oneDriveRequest.workSpec.constraints.requiredNetworkType)

        val gdriveRequest = AndroidSyncWorkScheduler.buildPeriodicRequest(SyncProviderKind.GOOGLE_DRIVE)
        assertEquals(NetworkType.CONNECTED, gdriveRequest.workSpec.constraints.requiredNetworkType)
    }

    @Test
    fun localAppBackendEnforcesExpectedVersionAndMovesToSubfolder() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val dir = tempFolder.newFolder("local-backend")
        val backend = LocalAppBackend(dir, ioDispatcher = dispatcher)

        val v1 = (backend.write("reminders.tsv", "a\tsomeday\tOne\n".toByteArray(), null) as WriteResult.Ok).newVersion
        // Creating again with null expectedVersion must conflict
        assertEquals(
            WriteResult.Conflict,
            backend.write("reminders.tsv", "b\tsomeday\tTwo\n".toByteArray(), null)
        )
        // Updating with stale version must conflict
        assertEquals(
            WriteResult.Conflict,
            backend.write("reminders.tsv", "b\tsomeday\tTwo\n".toByteArray(), "stale-version")
        )
        // Updating with matching version succeeds
        assertTrue(
            backend.write("reminders.tsv", "a\tsomeday\tOne edited\n".toByteArray(), v1) is WriteResult.Ok
        )

        // Move conflict copy into Conflicts/
        File(dir, "reminders (1).tsv").writeText("x\tsomeday\tExtra\n")
        assertTrue(backend.moveToSubfolder("reminders (1).tsv", "Conflicts") is WriteResult.Ok)
        assertFalse(File(dir, "reminders (1).tsv").exists())
        assertTrue(File(dir, "Conflicts/reminders (1).tsv").exists())
    }

    @Test
    fun viewModelConnectMergeConflictAndStopSyncingEndToEnd() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        Dispatchers.setMain(dispatcher)
        try {
            val localDir = tempFolder.newFolder("vm-sync")
            val repo = createRepo(localDir = localDir, dispatcher = dispatcher)
            repo.addReminder("phone-111111\t2026-12-28 10:00\tPhone task")

            val settingsState = MutableStateFlow(AppSettings())
            val settingsRepo = object : SettingsRepository {
                override val settings: Flow<AppSettings> = settingsState
                override suspend fun setAppearance(appearance: AppAppearance) {}
                override suspend fun setWeekendDays(days: List<Int>) {}
                override suspend fun setSwipeEnabled(enabled: Boolean) {}
                override suspend fun setSwipeLeftAction(action: SwipeAction) {}
                override suspend fun setSwipeRightAction(action: SwipeAction) {}
                override suspend fun setKeepCompleted(keep: Boolean) {}
                override suspend fun setAlertStyle(style: AlertStyle) {}
                override suspend fun setAlertSound(sound: AlertSound) {}
                override suspend fun setRingWhenSilent(enabled: Boolean) {}
                override suspend fun setNotificationsPrompted(prompted: Boolean) {}
                override suspend fun setSyncFolder(config: SyncFolderConfig) {
                    settingsState.update { it.copy(syncFolder = config) }
                }
            }
            val scheduledProviders = mutableListOf<SyncProviderKind>()
            val workScheduler = SyncWorkScheduler { scheduledProviders.add(it) }
            val alertReconciles = mutableListOf<Int>()
            val alertScheduler = object : AlertScheduler {
                override suspend fun reconcile(reminders: List<Reminder>, now: Instant, reportMissed: Boolean) {
                    alertReconciles.add(reminders.size)
                }
                override suspend fun scheduleTestAlert(profile: AlertProfile) {}
                override fun clearNotifiedForReminder(id: String) {}
            }

            val vm = RemindersViewModel(
                repository = repo,
                settingsRepository = settingsRepo,
                alertScheduler = alertScheduler,
                clock = { fixedNow },
                zoneProvider = { utc },
                completionDelayMs = 0L,
                syncWorkScheduler = workScheduler
            )
            advanceUntilIdle()

            val candidate = FakeFolderBackend(displayName = "WorkFolder")
            candidate.putText("reminders.tsv", "mac-222222\t2026-12-28 11:00\tMac task\n")
            candidate.putText("reminders-Mac.tsv", "extra-333333\t2026-12-28 12:00\tConflict task\n")

            vm.connectFolder(
                candidate,
                SyncFolderConfig(SyncProviderKind.DEVICE_FOLDER, "content://tree/work", "WorkFolder")
            )
            advanceUntilIdle()
            assertNotNull(vm.uiState.value.pendingFolderMerge)

            vm.resolvePendingFolderMerge(FolderMergeChoice.MERGE)
            advanceUntilIdle()
            assertNull(vm.uiState.value.pendingFolderMerge)
            assertEquals(2, vm.uiState.value.reminders.size)
            assertEquals(1, vm.uiState.value.visibleConflictCopies.size)
            assertEquals(listOf(SyncProviderKind.DEVICE_FOLDER), scheduledProviders)

            // Merge detected conflict copy through ViewModel
            vm.mergeConflictCopies()
            advanceUntilIdle()
            assertEquals(3, vm.uiState.value.reminders.size)
            assertTrue(vm.uiState.value.visibleConflictCopies.isEmpty())
            assertNotNull(candidate.getSubfolderText("Conflicts", "reminders-Mac.tsv"))

            // Stop syncing returns to local storage keeping all 3 reminders
            vm.stopSyncing()
            advanceUntilIdle()
            assertEquals(3, vm.uiState.value.reminders.size)
            assertTrue(vm.uiState.value.syncState.isLocal)
            assertEquals(SyncProviderKind.LOCAL, scheduledProviders.last())
            assertTrue(alertReconciles.last() == 3)
        } finally {
            Dispatchers.resetMain()
        }
    }

    // MARK: - Data-Safety Tests (Pre-Write Backups, Read-Back Verify, Incomplete Remote)

    @Test
    fun preWriteBackupSavesPreviousBytesAndKeepsLastFivePerFileName() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val localDir = tempFolder.newFolder("prewrite-backups")
        var seconds = 0L
        val backend = FakeFolderBackend(displayName = "Work")
        backend.putText("reminders.tsv", "r0\t2026-12-28 09:00\tInitial\n")
        backend.putText("completed.tsv", "c0\t2026-12-28 08:00\tDone 0\t\t{\"completedAt\":\"2026-12-28 08:05\"}\n")

        val repo = createRepo(
            backend = backend,
            localDir = localDir,
            now = { fixedNow.plusSeconds(seconds++) },
            dispatcher = dispatcher
        )
        repo.sync()

        // Overwrite reminders.tsv 7 times and completed.tsv 6 times.
        repeat(7) { idx ->
            repo.addReminder("r${idx + 1}\t2026-12-28 10:0$idx\tTask ${idx + 1}")
        }
        repeat(6) { idx ->
            repo.appendCompleted("c${idx + 1}\t2026-12-28 08:0$idx\tDone ${idx + 1}\t\t{\"completedAt\":\"2026-12-28 09:0$idx\"}")
        }

        val prewriteDir = File(localDir, "Backups/prewrite")
        assertTrue(prewriteDir.exists())
        val reminderBackups = prewriteDir.listFiles { f -> f.name.startsWith("reminders.tsv-") }.orEmpty()
        val completedBackups = prewriteDir.listFiles { f -> f.name.startsWith("completed.tsv-") }.orEmpty()

        assertEquals(5, reminderBackups.size)
        assertEquals(5, completedBackups.size)
        // Newest pre-write backup of reminders.tsv contains the state right before the 7th overwrite (r0..r6, not r7).
        val newestReminderBackup = reminderBackups.maxByOrNull { it.name }!!
        val backupText = newestReminderBackup.readText()
        assertTrue(backupText.contains("r6\t"))
        assertFalse(backupText.contains("r7\t"))
    }

    @Test
    fun readBackMismatchRetriesWriteOnceFromMemoryAndSucceeds() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val backend = FakeFolderBackend(displayName = "Work")
        backend.putText("reminders.tsv", "a-111111\t2026-12-28 09:00\tAlpha\n")
        val repo = createRepo(backend = backend, dispatcher = dispatcher)
        repo.sync()

        // First write is silently truncated to half its bytes; the automatic retry succeeds cleanly.
        var shortWritesRemaining = 1
        backend.writeBytesMutator = { name, bytes ->
            if (name == "reminders.tsv" && shortWritesRemaining > 0) {
                shortWritesRemaining--
                bytes.copyOf(bytes.size / 2)
            } else {
                bytes
            }
        }

        val updated = repo.addReminder("b-222222\t2026-12-28 11:00\tBeta")
        assertEquals(2, updated.size)
        assertEquals(0, shortWritesRemaining)
        assertEquals(2, backend.writeCounts["reminders.tsv"])
        assertTrue(repo.syncState.value.status is SyncStatus.Synced)
        assertTrue(backend.getText("reminders.tsv")!!.contains("b-222222\t2026-12-28 11:00\tBeta\n"))
    }

    @Test
    fun persistentShortWriteFlagsErrorKeepsLocalCacheAndRetriesPushOnNextSync() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val localDir = tempFolder.newFolder("short-write-recovery")
        val backend = FakeFolderBackend(displayName = "Work")
        backend.putText(
            "reminders.tsv",
            "a-111111\t2026-12-28 09:00\tAlpha\n" +
                "b-222222\t2026-12-28 10:00\tBeta\n"
        )
        val repo = createRepo(backend = backend, localDir = localDir, dispatcher = dispatcher)
        repo.sync()

        // Every write is truncated to 12 bytes (both initial write and the single automatic retry).
        backend.writeBytesMutator = { name, bytes ->
            if (name == "reminders.tsv") bytes.copyOf(minOf(12, bytes.size)) else bytes
        }

        val result = repo.addReminder("c-333333\t2026-12-28 11:00\tGamma")
        // 1. User's reminders remain safely in local cache & returned result.
        assertEquals(3, result.size)
        assertEquals(3, repo.loadCachedReminders().size)
        assertEquals(2, backend.writeCounts["reminders.tsv"]) // initial + 1 retry

        // 2. Clear unverified-write error message is surfaced in sync state.
        val status = repo.syncState.value.status
        assertTrue(status is SyncStatus.Error)
        assertEquals(
            "Couldn't verify the save to “Work”; your reminders are safe on this phone",
            (status as SyncStatus.Error).message
        )

        // 3. Remote currently holds truncated garbage, and recovery state is persisted across restart.
        assertEquals(12, backend.getText("reminders.tsv")!!.length)
        val restartedRepo = createRepo(backend = backend, localDir = localDir, dispatcher = dispatcher)

        // 4. Provider recovers; next sync MUST push the good local cache instead of adopting the truncated remote file!
        backend.writeBytesMutator = null
        val synced = restartedRepo.sync()
        assertEquals(3, synced.reminders.size)
        assertTrue(restartedRepo.syncState.value.status is SyncStatus.Synced)
        val restoredRemote = backend.getText("reminders.tsv")!!
        assertTrue(restoredRemote.contains("a-111111"))
        assertTrue(restoredRemote.contains("b-222222"))
        assertTrue(restoredRemote.contains("c-333333"))
    }

    @Test
    fun readBackFailureAfterWriteTriggersSingleRetryAndCachePushRecovery() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val localDir = tempFolder.newFolder("readback-fail")
        val backend = FakeFolderBackend(displayName = "Nextcloud")
        backend.putText("reminders.tsv", "a-111111\t2026-12-28 09:00\tAlpha\n")
        val repo = createRepo(backend = backend, localDir = localDir, dispatcher = dispatcher)
        repo.sync()

        // Allow the initial read for RMW, then fail all subsequent reads (both verification read-backs).
        var allowNextRead = true
        backend.readInterceptor = {
            if (allowNextRead) {
                allowNextRead = false
                null
            } else {
                throw BackendException("Read-back failed", isOfflineOrTransient = true)
            }
        }

        val updated = repo.addReminder("b-222222\t2026-12-28 11:00\tBeta")
        assertEquals(2, updated.size)
        assertEquals(2, backend.writeCounts["reminders.tsv"]) // initial + 1 retry
        val status = repo.syncState.value.status as SyncStatus.Error
        assertEquals(
            "Couldn't verify the save to “Nextcloud”; your reminders are safe on this phone",
            status.message
        )

        // Simulate bad remote bytes while read-back was broken, then restore reads and sync.
        backend.readInterceptor = null
        backend.putText("reminders.tsv", "corrupted-half-line")

        val synced = repo.sync()
        assertEquals(2, synced.reminders.size)
        assertTrue(repo.syncState.value.status is SyncStatus.Synced)
        assertTrue(backend.getText("reminders.tsv")!!.contains("b-222222"))
    }

    @Test
    fun incompleteRemoteHeuristicFlagsMidLineTruncationAndSharpDropsWithoutFalsePositives() {
        val fourLines = listOf(
            "r1\t2026-12-28 09:00\tOne",
            "r2\t2026-12-28 10:00\tTwo",
            "r3\t2026-12-28 11:00\tThree",
            "r4\t2026-12-28 12:00\tFour"
        ).joinToString("\n") + "\n"

        // Mid-line truncation (no trailing newline, shorter than last synced)
        val truncatedMidLine = "r1\t2026-12-28 09:00\tOne\nr2\t2026-12-28 10:00\tTwo\nr3\t2026-12"
        assertTrue(IncompleteRemoteDetector.inspect(truncatedMidLine, fourLines, zone = utc).isSuspicious)

        // Fewer than half the reminders (4 -> 1 and 4 -> 0)
        val oneLine = "r1\t2026-12-28 09:00\tOne\n"
        assertTrue(IncompleteRemoteDetector.inspect(oneLine, fourLines, zone = utc).isSuspicious)
        assertTrue(IncompleteRemoteDetector.inspect("", fourLines, zone = utc).isSuspicious)

        // Accounting for local deletes (4 - 3 = 1 -> 1 is NOT suspicious)
        assertFalse(IncompleteRemoteDetector.inspect(oneLine, fourLines, localDeletes = 3, zone = utc).isSuspicious)

        // Normal edits / deletes that should NOT trigger false positives:
        // 4 -> 2 (exact half, not fewer than half)
        val twoLines = "r1\t2026-12-28 09:00\tOne\nr2\t2026-12-28 10:00\tTwo\n"
        assertFalse(IncompleteRemoteDetector.inspect(twoLines, fourLines, zone = utc).isSuspicious)
        // 2 -> 1
        assertFalse(IncompleteRemoteDetector.inspect(oneLine, twoLines, zone = utc).isSuspicious)
        // 1 -> 0 (clearing the last reminder on another device)
        assertFalse(IncompleteRemoteDetector.inspect("", oneLine, zone = utc).isSuspicious)
        // 1 -> truncated mid-line IS still caught!
        assertTrue(IncompleteRemoteDetector.inspect("r1\t2026-12", oneLine, zone = utc).isSuspicious)
    }

    @Test
    fun syncDetectsTruncatedRemoteFileAndResolvesWithKeepPhoneOrUseFolder() = runTest {
        val dispatcher = StandardTestDispatcher(testScheduler)
        val fourLines = listOf(
            "r1\t2026-12-28 09:00\tOne",
            "r2\t2026-12-28 10:00\tTwo",
            "r3\t2026-12-28 11:00\tThree",
            "r4\t2026-12-28 12:00\tFour"
        ).joinToString("\n") + "\n"

        // Case 1: Truncated mid-line remote file -> Keep this phone's rewrites folder & backs up remote
        run {
            val localDir = tempFolder.newFolder("incomplete-keep-local")
            val backend = FakeFolderBackend(displayName = "Shared")
            backend.putText("reminders.tsv", fourLines)
            val repo = createRepo(backend = backend, localDir = localDir, dispatcher = dispatcher)
            assertEquals(4, repo.sync().reminders.size)

            // Another device truncates reminders.tsv mid-line.
            backend.putText("reminders.tsv", "r1\t2026-12-28 09:00\tOne\nr2\t2026-12")

            val synced = repo.sync()
            // Must NOT adopt truncated file: local cache still has all 4 reminders.
            assertEquals(4, synced.reminders.size)
            assertEquals(4, repo.loadCachedReminders().size)
            val incomplete = repo.syncState.value.incompleteRemoteCopy
            assertNotNull(incomplete)
            assertEquals(1, incomplete!!.remoteCount)
            assertEquals(4, incomplete.localCount)

            // User chooses "Keep this phone's": rewrites remote from local cache + backs up truncated copy.
            val kept = repo.keepLocalOverIncompleteRemote()
            assertEquals(4, kept.reminders.size)
            assertNull(repo.syncState.value.incompleteRemoteCopy)
            assertTrue(repo.syncState.value.status is SyncStatus.Synced)
            assertEquals(fourLines, backend.getText("reminders.tsv"))
            val backups = File(localDir, "Backups").listFiles { f -> f.name.startsWith("reminders-incomplete-folder-") }.orEmpty()
            assertEquals(1, backups.size)
        }

        // Case 2: Remote dropped from 4 to 1 reminder -> Use the folder's adopts it & backs up phone's copy
        run {
            val localDir = tempFolder.newFolder("incomplete-use-folder")
            val backend = FakeFolderBackend(displayName = "Shared")
            backend.putText("reminders.tsv", fourLines)
            val repo = createRepo(backend = backend, localDir = localDir, dispatcher = dispatcher)
            assertEquals(4, repo.sync().reminders.size)

            backend.putText("reminders.tsv", "r1\t2026-12-28 09:00\tOne\n")
            val synced = repo.sync()
            assertEquals(4, synced.reminders.size)
            assertNotNull(repo.syncState.value.incompleteRemoteCopy)

            val adopted = repo.acceptIncompleteRemote()
            assertEquals(1, adopted.reminders.size)
            assertEquals("r1", adopted.reminders.first().id)
            assertNull(repo.syncState.value.incompleteRemoteCopy)
            assertTrue(repo.syncState.value.status is SyncStatus.Synced)
            val backups = File(localDir, "Backups").listFiles { f -> f.name.startsWith("reminders-device-") }.orEmpty()
            assertEquals(1, backups.size)
            assertTrue(backups.first().readText().contains("r4\t"))
        }
    }
}
