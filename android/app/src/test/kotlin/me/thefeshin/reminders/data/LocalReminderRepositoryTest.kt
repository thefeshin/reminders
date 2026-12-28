package me.thefeshin.reminders.data

import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.runTest
import me.thefeshin.reminders.core.ReminderLine
import me.thefeshin.reminders.core.ReminderMeta
import me.thefeshin.reminders.core.ReminderTSVLine
import me.thefeshin.reminders.core.RepeatRule
import me.thefeshin.reminders.core.RepeatUnit
import me.thefeshin.reminders.core.Subtask
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.time.Instant
import java.time.ZoneOffset

class LocalReminderRepositoryTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private val utc = ZoneOffset.UTC
    private val fixedNow = Instant.parse("2026-12-28T10:00:00Z")

    private fun createRepo(
        dir: File = tempFolder.newFolder("data"),
        now: () -> Instant = { fixedNow },
        dispatcher: kotlinx.coroutines.CoroutineDispatcher
    ): LocalReminderRepository = LocalReminderRepository(
        directory = dir,
        backupsDirectory = File(dir, "backups"),
        zoneProvider = { utc },
        nowProvider = now,
        ioDispatcher = dispatcher
    )

    @Test
    fun readModifyWritePreservesBlankAndMalformedLinesAndWritesAtomically() = runTest {
        val dir = tempFolder.newFolder("rmw")
        val repo = createRepo(dir, dispatcher = StandardTestDispatcher(testScheduler))
        val file = File(dir, LocalReminderRepository.REMINDERS_FILE_NAME)
        file.writeText("\nmalformed-line\nfirst-111111\t2026-12-28 09:00\tFirst\n")

        val added = repo.addReminder("second-222222\t2026-12-29 09:00\tSecond")
        assertEquals(2, added.size)

        val raw = file.readText()
        assertTrue(raw.startsWith("\nmalformed-line\n"))
        assertTrue(raw.contains("second-222222\t2026-12-29 09:00\tSecond\n"))
        // No temp files left behind
        val leftoverTmp = dir.listFiles()?.filter { it.name.endsWith(".tmp") }.orEmpty()
        assertTrue(leftoverTmp.isEmpty())
    }

    @Test
    fun addReminderResolvesIdCollisionOnFreshFile() = runTest {
        val dir = tempFolder.newFolder("collision")
        val repo = createRepo(dir, dispatcher = StandardTestDispatcher(testScheduler))
        repo.addReminder("dup-111111\tsomeday\tFirst")
        val result = repo.addReminder("dup-111111\tsomeday\tSecond")

        assertEquals(2, result.size)
        val ids = result.map { it.id }.toSet()
        assertEquals(2, ids.size)
        assertTrue("dup-111111" in ids)
    }

    @Test
    fun deleteAndReinsertUndoRestoresExactLineAndPosition() = runTest {
        val dir = tempFolder.newFolder("delete-undo")
        val repo = createRepo(dir, dispatcher = StandardTestDispatcher(testScheduler))
        val file = File(dir, LocalReminderRepository.REMINDERS_FILE_NAME)
        val original = listOf(
            "a-111111\t2026-12-28 09:00\tAlpha",
            "b-222222\t2026-12-28 10:00\tBeta\tSome **notes**",
            "c-333333\t2026-12-28 11:00\tGamma"
        ).joinToString("\n") + "\n"
        file.writeText(original)

        val removed = repo.deleteReminder("b-222222")
        assertNotNull(removed)
        assertEquals(1, removed!!.index)
        assertEquals(2, removed.reminders.size)

        val restored = repo.reinsertReminder(removed.removedLine, removed.index)
        assertEquals(3, restored.size)
        assertEquals(original, file.readText())
    }

    @Test
    fun completeKeepingNonRepeatingMovesToCompletedAndUndoRestoresBoth() = runTest {
        val dir = tempFolder.newFolder("keep-nonrep")
        val repo = createRepo(dir, dispatcher = StandardTestDispatcher(testScheduler))
        repo.addReminder("task-111111\t2026-12-28 09:00\tSubmit report\tNotes")

        val result = repo.completeKeeping("task-111111", now = fixedNow)
        assertNotNull(result)
        assertTrue(result!!.action is CompletedKeepingAction.Removed)
        assertTrue(result.reminders.isEmpty())
        assertEquals(1, result.completed.size)
        assertEquals("Submit report", result.completed.first().title)
        assertEquals("2026-12-28 10:00", result.completed.first().tsv.meta.completedAt)

        val action = result.action as CompletedKeepingAction.Removed
        val undone = repo.undoCompleteKeeping(
            completedLine = result.completedLine,
            restoreAction = UndoCompleteRestoreAction.Reinsert(action.removedLine, action.index)
        )
        assertEquals(1, undone.reminders.size)
        assertEquals("task-111111", undone.reminders.first().id)
        assertTrue(undone.completed.isEmpty())
    }

    @Test
    fun completeKeepingRepeatingAdvancesDueResetsSubtasksAndSnapshotsPreAdvanceState() = runTest {
        val dir = tempFolder.newFolder("keep-rep")
        val repo = createRepo(dir, dispatcher = StandardTestDispatcher(testScheduler))
        val meta = ReminderMeta(
            repeatRule = RepeatRule(RepeatUnit.DAY, 1),
            subtasks = listOf(
                Subtask(id = "s1aaaa", title = "Step 1", done = true),
                Subtask(id = "s2bbbb", title = "Step 2", done = false)
            )
        )
        val line = ReminderLine.make(
            id = "standup-111111",
            dueRaw = "2026-12-28 09:00",
            title = "Stand-up",
            notes = "Daily check",
            meta = meta
        )
        repo.addReminder(line)

        val result = repo.completeKeeping("standup-111111", now = fixedNow)
        assertNotNull(result)
        val action = result!!.action as CompletedKeepingAction.Advanced
        assertEquals(1, result.reminders.size)
        val advanced = result.reminders.first()
        assertEquals("2026-12-29 09:00", advanced.dueRaw)
        assertTrue(advanced.subtasks.all { !it.done })
        assertEquals(RepeatRule(RepeatUnit.DAY, 1), advanced.repeatRule)

        // Snapshot in completed.tsv preserves original due, exact subtask done states, and drops repeatRule
        assertEquals(1, result.completed.size)
        val completed = result.completed.first()
        assertEquals("2026-12-28 09:00", completed.dueRaw)
        assertNull(completed.tsv.meta.repeatRule)
        assertTrue(completed.subtasks[0].done)
        assertFalse(completed.subtasks[1].done)

        // Undo restores original line and removes completed snapshot
        val undone = repo.undoCompleteKeeping(
            completedLine = result.completedLine,
            restoreAction = UndoCompleteRestoreAction.Replace("standup-111111", action.oldLine)
        )
        assertEquals("2026-12-28 09:00", undone.reminders.first().dueRaw)
        assertTrue(undone.reminders.first().subtasks[0].done)
        assertTrue(undone.completed.isEmpty())
    }

    @Test
    fun completeKeepingRollsBackCompletedWhenSecondWriteFails() = runTest {
        val dir = tempFolder.newFolder("rollback-fail")
        val repo = createRepo(dir, dispatcher = StandardTestDispatcher(testScheduler))
        repo.addReminder("task-111111\t2026-12-28 09:00\tImportant task")

        repo.onBeforeCompleteKeepingActiveWrite = {
            throw IOException("Simulated disk error")
        }

        var caught: IOException? = null
        try {
            repo.completeKeeping("task-111111", now = fixedNow)
        } catch (e: IOException) {
            caught = e
        }

        assertNotNull(caught)
        // Completed log must be rolled back (empty), active reminder still present
        assertTrue(repo.loadCompleted().isEmpty())
        assertEquals(1, repo.loadReminders().size)
    }

    @Test
    fun completeKeepingRollsBackCompletedWhenReminderDisappearsConcurrently() = runTest {
        val dir = tempFolder.newFolder("rollback-gone")
        val repo = createRepo(dir, dispatcher = StandardTestDispatcher(testScheduler))
        repo.addReminder("task-111111\t2026-12-28 09:00\tVanishing task")

        repo.onBeforeCompleteKeepingActiveWrite = {
            File(dir, LocalReminderRepository.REMINDERS_FILE_NAME).writeText("")
        }

        val result = repo.completeKeeping("task-111111", now = fixedNow)
        assertNull(result)
        assertTrue(repo.loadCompleted().isEmpty())
    }

    @Test
    fun restoreCompletedGeneratesNewIdOnCollisionAndRemovesFromCompleted() = runTest {
        val dir = tempFolder.newFolder("restore-collision")
        val repo = createRepo(dir, dispatcher = StandardTestDispatcher(testScheduler))
        repo.addReminder("standup-111111\t2026-12-29 09:00\tStand-up")
        val completedLine = "standup-111111\t2026-12-28 09:00\tStand-up\t\t{\"completedAt\":\"2026-12-28 10:00\"}"
        repo.appendCompleted(completedLine)

        val restored = repo.restoreCompleted(completedLine)
        assertNotNull(restored)
        assertEquals(2, restored!!.reminders.size)
        assertTrue(restored.completed.isEmpty())
        val restoredItem = restored.reminders.first { it.dueRaw == "2026-12-28 09:00" }
        assertNotEquals("standup-111111", restoredItem.id)
        assertNull(restoredItem.meta.completedAt)
    }

    @Test
    fun clearCompletedCreatesBackupFileAndPrunesBeyondTen() = runTest {
        val dir = tempFolder.newFolder("clear-backups")
        val backupsDir = File(dir, "backups")
        var tick = 0L
        val repo = createRepo(
            dir = dir,
            now = { fixedNow.plusSeconds(tick++) },
            dispatcher = StandardTestDispatcher(testScheduler)
        )

        repeat(12) { idx ->
            repo.appendCompleted("item-$idx\tsomeday\tItem $idx\t\t{\"completedAt\":\"2026-12-28 10:00\"}")
            val cleared = repo.clearCompleted()
            assertTrue(cleared.isEmpty())
        }

        val backupFiles = backupsDir.listFiles { f -> f.name.startsWith("completed-clear-") && f.extension == "tsv" }
        assertNotNull(backupFiles)
        assertEquals(10, backupFiles!!.size)
    }
}
