package me.thefeshin.reminders.ui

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
import me.thefeshin.reminders.core.RepeatRule
import me.thefeshin.reminders.core.RepeatUnit
import me.thefeshin.reminders.core.Subtask
import me.thefeshin.reminders.data.AlertScheduler
import me.thefeshin.reminders.data.AppAppearance
import me.thefeshin.reminders.data.AppSettings
import me.thefeshin.reminders.data.LocalReminderRepository
import me.thefeshin.reminders.data.SettingsRepository
import me.thefeshin.reminders.data.SwipeAction
import me.thefeshin.reminders.sync.SyncFolderConfig
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.time.Instant
import java.time.ZoneOffset

@OptIn(ExperimentalCoroutinesApi::class)
class RemindersViewModelTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private val testDispatcher = StandardTestDispatcher()
    private val utc = ZoneOffset.UTC
    private val now = Instant.parse("2026-12-28T10:00:00Z")

    private class FakeSettingsRepository(
        initial: AppSettings = AppSettings()
    ) : SettingsRepository {
        val state = MutableStateFlow(initial)
        override val settings: Flow<AppSettings> = state
        override suspend fun setAppearance(appearance: AppAppearance) {
            state.update { it.copy(appearance = appearance) }
        }
        override suspend fun setWeekendDays(days: List<Int>) {
            state.update { it.copy(weekendDays = days) }
        }
        override suspend fun setSwipeEnabled(enabled: Boolean) {
            state.update { it.copy(swipeEnabled = enabled) }
        }
        override suspend fun setSwipeLeftAction(action: SwipeAction) {
            state.update { it.copy(swipeLeftAction = action) }
        }
        override suspend fun setSwipeRightAction(action: SwipeAction) {
            state.update { it.copy(swipeRightAction = action) }
        }
        override suspend fun setKeepCompleted(keep: Boolean) {
            state.update { it.copy(keepCompleted = keep) }
        }
        override suspend fun setAlertStyle(style: AlertStyle) {
            state.update { it.copy(alertStyle = style) }
        }
        override suspend fun setAlertSound(sound: AlertSound) {
            state.update { it.copy(alertSound = sound) }
        }
        override suspend fun setRingWhenSilent(enabled: Boolean) {
            state.update { it.copy(ringWhenSilent = enabled) }
        }
        override suspend fun setNotificationsPrompted(prompted: Boolean) {
            state.update { it.copy(notificationsPrompted = prompted) }
        }
        override suspend fun setSyncFolder(config: SyncFolderConfig) {
            state.update { it.copy(syncFolder = config) }
        }
    }

    private class RecordingAlertScheduler : AlertScheduler {
        var reconcileCount = 0
        var lastReportMissed = false
        var testAlertProfiles = mutableListOf<AlertProfile>()
        var clearedNotifiedIds = mutableListOf<String>()

        override suspend fun reconcile(reminders: List<Reminder>, now: Instant, reportMissed: Boolean) {
            reconcileCount++
            lastReportMissed = reportMissed
        }

        override suspend fun scheduleTestAlert(profile: AlertProfile) {
            testAlertProfiles.add(profile)
        }

        override fun clearNotifiedForReminder(id: String) {
            clearedNotifiedIds.add(id)
        }
    }

    @Before
    fun setUp() {
        Dispatchers.setMain(testDispatcher)
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    private fun createViewModel(
        settings: AppSettings = AppSettings()
    ): Triple<RemindersViewModel, File, RecordingAlertScheduler> {
        val dir = tempFolder.newFolder()
        val repo = LocalReminderRepository(
            directory = dir,
            zoneProvider = { utc },
            nowProvider = { now },
            ioDispatcher = testDispatcher
        )
        val settingsRepo = FakeSettingsRepository(settings)
        val scheduler = RecordingAlertScheduler()
        val vm = RemindersViewModel(
            repository = repo,
            settingsRepository = settingsRepo,
            alertScheduler = scheduler,
            clock = { now },
            zoneProvider = { utc },
            completionDelayMs = 0L
        )
        return Triple(vm, dir, scheduler)
    }

    @Test
    fun addUpdateToggleSubtaskAndDeleteWithUndo() = runTest(testDispatcher) {
        val (vm, _, scheduler) = createViewModel()
        advanceUntilIdle()
        assertFalse(vm.uiState.value.isLoading)
        assertTrue(vm.uiState.value.reminders.isEmpty())

        vm.add(
            ReminderDraftInput(
                title = "Prepare demo",
                notes = "Check **slides**",
                due = ReminderDueInput.DateTime(Instant.parse("2026-12-28T15:00:00Z")),
                repeatRule = null,
                subtasks = listOf(Subtask(id = "sub111", title = "Export PDF", done = false))
            )
        )
        advanceUntilIdle()
        assertEquals(1, vm.uiState.value.reminders.size)
        val created = vm.uiState.value.reminders.first()
        assertEquals("Prepare demo", created.title)
        assertEquals(1, created.subtasks.size)
        assertTrue(scheduler.reconcileCount >= 2)

        // Toggle subtask
        vm.setSubtask(created, "sub111", true)
        advanceUntilIdle()
        assertTrue(vm.uiState.value.reminders.first().subtasks.first().done)

        // Update title
        vm.update(
            vm.uiState.value.reminders.first(),
            ReminderDraftInput(
                title = "Prepare final demo",
                notes = "Updated",
                due = ReminderDueInput.Undated,
                repeatRule = null,
                subtasks = vm.uiState.value.reminders.first().subtasks
            )
        )
        advanceUntilIdle()
        assertEquals("Prepare final demo", vm.uiState.value.reminders.first().title)
        assertEquals("someday", vm.uiState.value.reminders.first().dueRaw)

        // Delete + Undo
        vm.delete(vm.uiState.value.reminders.first())
        advanceUntilIdle()
        assertTrue(vm.uiState.value.reminders.isEmpty())
        assertEquals("Deleted", vm.uiState.value.undoPrompt?.message)

        vm.undoLastAction()
        advanceUntilIdle()
        assertEquals(1, vm.uiState.value.reminders.size)
        assertEquals("Prepare final demo", vm.uiState.value.reminders.first().title)
    }

    @Test
    fun repeatingMarkDoneAdvancesResetsSubtasksAndSupportsUndo() = runTest(testDispatcher) {
        val (vm, _, _) = createViewModel(AppSettings(keepCompleted = false))
        advanceUntilIdle()

        vm.add(
            ReminderDraftInput(
                title = "Daily standup",
                notes = "",
                due = ReminderDueInput.DateTime(Instant.parse("2026-12-28T09:00:00Z")),
                repeatRule = RepeatRule(RepeatUnit.DAY, 1),
                subtasks = listOf(Subtask(id = "a1b2c3", title = "Collect notes", done = true))
            )
        )
        advanceUntilIdle()

        vm.complete(vm.uiState.value.reminders.first())
        advanceUntilIdle()

        val advanced = vm.uiState.value.reminders.first()
        assertEquals("2026-12-29 09:00", advanced.dueRaw)
        assertFalse(advanced.subtasks.first().done)
        assertTrue(vm.uiState.value.undoPrompt?.message?.startsWith("Next: ") == true)

        vm.undoLastAction()
        advanceUntilIdle()
        val reverted = vm.uiState.value.reminders.first()
        assertEquals("2026-12-28 09:00", reverted.dueRaw)
        assertTrue(reverted.subtasks.first().done)
    }

    @Test
    fun keepCompletedFlowRestoreDeletePermanentlyClearCompletedAndUndo() = runTest(testDispatcher) {
        val (vm, dir, _) = createViewModel(AppSettings(keepCompleted = true))
        advanceUntilIdle()

        vm.add(
            ReminderDraftInput(
                title = "Pay invoice",
                notes = "Invoice #42",
                due = ReminderDueInput.DateTime(Instant.parse("2026-12-28T09:00:00Z")),
                repeatRule = null,
                subtasks = emptyList()
            )
        )
        advanceUntilIdle()

        // Mark done -> moves to Completed
        vm.markDoneImmediately(vm.uiState.value.reminders.first())
        advanceUntilIdle()
        assertTrue(vm.uiState.value.reminders.isEmpty())
        assertEquals(1, vm.uiState.value.completed.size)
        assertEquals("Moved to Completed", vm.uiState.value.undoPrompt?.message)

        // Undo mark done -> back in reminders, removed from completed
        vm.undoLastAction()
        advanceUntilIdle()
        assertEquals(1, vm.uiState.value.reminders.size)
        assertTrue(vm.uiState.value.completed.isEmpty())

        // Mark done again, then restore from Completed
        vm.markDoneImmediately(vm.uiState.value.reminders.first())
        advanceUntilIdle()
        val entry = vm.uiState.value.completed.first()

        vm.restore(entry)
        advanceUntilIdle()
        assertEquals(1, vm.uiState.value.reminders.size)
        assertTrue(vm.uiState.value.completed.isEmpty())
        assertEquals("Restored", vm.uiState.value.undoPrompt?.message)

        // Undo restore -> back in completed, removed from active
        vm.undoLastAction()
        advanceUntilIdle()
        assertTrue(vm.uiState.value.reminders.isEmpty())
        assertEquals(1, vm.uiState.value.completed.size)

        // Delete permanently + undo
        vm.deletePermanently(vm.uiState.value.completed.first())
        advanceUntilIdle()
        assertTrue(vm.uiState.value.completed.isEmpty())
        vm.undoLastAction()
        advanceUntilIdle()
        assertEquals(1, vm.uiState.value.completed.size)

        // Clear completed creates backup + supports undo
        vm.clearCompleted()
        advanceUntilIdle()
        assertTrue(vm.uiState.value.completed.isEmpty())
        val backups = File(dir, "backups").listFiles().orEmpty()
        assertEquals(1, backups.size)

        vm.undoLastAction()
        advanceUntilIdle()
        assertEquals(1, vm.uiState.value.completed.size)
    }

    @Test
    fun settingsMutationsEnforceWeekendInvariantAndPersist() = runTest(testDispatcher) {
        val (vm, _, _) = createViewModel(AppSettings(weekendDays = listOf(5)))
        advanceUntilIdle()

        // Cannot deselect the last remaining weekend day
        vm.toggleWeekendDay(5)
        advanceUntilIdle()
        assertEquals(listOf(5), vm.uiState.value.settings.weekendDays)

        // Adding Saturday works
        vm.toggleWeekendDay(6)
        advanceUntilIdle()
        assertEquals(listOf(5, 6), vm.uiState.value.settings.weekendDays)

        vm.setAppearance(AppAppearance.DARK)
        vm.setSwipeLeftAction(SwipeAction.EDIT)
        vm.setSwipeRightAction(SwipeAction.NONE)
        vm.setSwipeEnabled(false)
        vm.setKeepCompleted(true)
        advanceUntilIdle()

        val s = vm.uiState.value.settings
        assertEquals(AppAppearance.DARK, s.appearance)
        assertEquals(SwipeAction.EDIT, s.swipeLeftAction)
        assertEquals(SwipeAction.NONE, s.swipeRightAction)
        assertFalse(s.swipeEnabled)
        assertTrue(s.keepCompleted)
    }

    @Test
    fun alertProfileMutationsReconcileAndTriggerTestAlert() = runTest(testDispatcher) {
        val (vm, _, scheduler) = createViewModel()
        advanceUntilIdle()
        val initialReconciles = scheduler.reconcileCount
        assertTrue(scheduler.lastReportMissed)

        vm.setAlertStyle(AlertStyle.SOUND_ONLY)
        vm.setAlertSound(AlertSound.BELL)
        vm.setRingWhenSilent(true)
        advanceUntilIdle()

        val profile = vm.uiState.value.settings.alertProfile
        assertEquals(AlertStyle.SOUND_ONLY, profile.style)
        assertEquals(AlertSound.BELL, profile.sound)
        assertTrue(profile.ringWhenSilent)
        assertTrue(scheduler.reconcileCount > initialReconciles)
        assertFalse(scheduler.lastReportMissed)

        vm.sendTestAlert()
        advanceUntilIdle()
        assertEquals(listOf(profile), scheduler.testAlertProfiles)
    }
}
