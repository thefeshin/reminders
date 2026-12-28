package me.thefeshin.reminders.model

import androidx.compose.ui.graphics.Color
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.runTest
import me.thefeshin.reminders.core.CompletedEntry
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.core.ReminderMeta
import me.thefeshin.reminders.core.ReminderTSVLine
import me.thefeshin.reminders.core.RepeatRule
import me.thefeshin.reminders.core.RepeatUnit
import me.thefeshin.reminders.data.AppAppearance
import me.thefeshin.reminders.data.DataStoreSettingsRepository
import me.thefeshin.reminders.data.SwipeAction
import me.thefeshin.reminders.data.WeekendLocaleHelper
import me.thefeshin.reminders.data.skipsCaption
import me.thefeshin.reminders.ui.markdown.MarkdownInline
import me.thefeshin.reminders.ui.markdown.MarkdownInlineColors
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
import java.util.Locale

class AppLogicTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun weekendDefaultsMatchRegionRules() {
        assertEquals(listOf(6, 7), WeekendLocaleHelper.detectByRegionFallback(Locale.US))
        assertEquals(listOf(5), WeekendLocaleHelper.detectByRegionFallback(Locale.Builder().setLanguage("fa").setRegion("IR").build()))
        assertEquals(listOf(5, 6), WeekendLocaleHelper.detectByRegionFallback(Locale.Builder().setLanguage("ar").setRegion("SA").build()))
        assertEquals(listOf(7), WeekendLocaleHelper.detectByRegionFallback(Locale.Builder().setLanguage("en").setRegion("IN").build()))

        assertEquals("Skips Sat & Sun", RepeatRule(RepeatUnit.WEEKDAY).skipsCaption(Locale.US))
        assertEquals("Skips Fri", RepeatRule(RepeatUnit.WEEKDAY, weekend = listOf(5)).skipsCaption(Locale.US))
        assertNull(RepeatRule(RepeatUnit.DAY, 1).skipsCaption(Locale.US))
    }

    @Test
    fun dataStoreSettingsRepositoryProvidesExpectedDefaultsAndPersists() = runTest {
        val file = File(tempFolder.newFolder("ds"), "settings.preferences_pb")
        val dataStore = PreferenceDataStoreFactory.create(
            scope = backgroundScope,
            produceFile = { file }
        )
        val repo = DataStoreSettingsRepository(
            dataStore = dataStore,
            defaultWeekendProvider = { listOf(5, 6) }
        )

        val defaults = repo.settings.first()
        assertEquals(AppAppearance.SYSTEM, defaults.appearance)
        assertEquals(listOf(5, 6), defaults.weekendDays)
        assertTrue(defaults.swipeEnabled)
        assertEquals(SwipeAction.DELETE, defaults.swipeLeftAction)
        assertEquals(SwipeAction.MARK_DONE, defaults.swipeRightAction)
        assertFalse(defaults.keepCompleted)

        repo.setAppearance(AppAppearance.DARK)
        repo.setKeepCompleted(true)
        repo.setWeekendDays(listOf(5))
        val updated = repo.settings.first()
        assertEquals(AppAppearance.DARK, updated.appearance)
        assertTrue(updated.keepCompleted)
        assertEquals(listOf(5), updated.weekendDays)
    }

    @Test
    fun swipePhysicsMatchesThresholdFlingAndRubberBandRules() {
        assertEquals(
            SwipeOutcome.COMMIT,
            SwipePhysics.swipeOutcome(translationDp = 170.0, velocityDpPerSec = 0.0, widthDp = 400.0, action = SwipeAction.MARK_DONE)
        )
        assertEquals(
            SwipeOutcome.CANCEL,
            SwipePhysics.swipeOutcome(translationDp = 120.0, velocityDpPerSec = 0.0, widthDp = 400.0, action = SwipeAction.MARK_DONE)
        )
        assertEquals(
            SwipeOutcome.COMMIT,
            SwipePhysics.swipeOutcome(translationDp = 40.0, velocityDpPerSec = 950.0, widthDp = 400.0, action = SwipeAction.MARK_DONE)
        )
        assertEquals(
            SwipeOutcome.CANCEL,
            SwipePhysics.swipeOutcome(translationDp = 220.0, velocityDpPerSec = -900.0, widthDp = 400.0, action = SwipeAction.MARK_DONE)
        )
        assertEquals(
            SwipeOutcome.CANCEL,
            SwipePhysics.swipeOutcome(translationDp = 250.0, velocityDpPerSec = 0.0, widthDp = 400.0, action = SwipeAction.NONE)
        )

        val noneOffset = SwipePhysics.swipeVisualOffset(200.0, 400.0, SwipeAction.NONE)
        assertTrue(noneOffset > 0.0 && noneOffset < SwipePhysics.NONE_MAX_OFFSET_DP)

        assertTrue(SwipePhysics.shouldBeginHorizontalSwipe(30.0, 10.0))
        assertFalse(SwipePhysics.shouldBeginHorizontalSwipe(10.0, 30.0))

        val spec = SwipeDemoSpec.parse("standup-notes-a1b2c3:right:0.48")
        assertNotNull(spec)
        assertEquals("standup-notes-a1b2c3", spec!!.reminderId)
        assertEquals(SwipeDemoSpec.Direction.RIGHT, spec.direction)
        assertEquals(0.48, spec.fraction, 0.001)
    }

    @Test
    fun sectionGroupingAndScheduleFormattingMatchSpec() {
        val zone = ZoneOffset.UTC
        val now = Instant.parse("2026-12-28T10:00:00Z")
        val reminders = listOf(
            Reminder("1", "2026-12-28 08:30", Instant.parse("2026-12-28T08:30:00Z"), "Overdue"),
            Reminder("2", "2026-12-28 14:00", Instant.parse("2026-12-28T14:00:00Z"), "Today"),
            Reminder("3", "2026-12-29 09:00", Instant.parse("2026-12-29T09:00:00Z"), "Tomorrow"),
            Reminder("4", "2027-01-01 09:00", Instant.parse("2027-01-01T09:00:00Z"), "Next Year"),
            Reminder("5", "someday", null, "Later")
        )

        val sections = ReminderSection.group(reminders, now = now, zone = zone)
        assertEquals(listOf("Due", "Today", "Tomorrow", "Friday, Jan 1, 2027", "Later"), sections.map { it.title })
        assertEquals("1 due · 4 upcoming", ReminderFormat.agendaSummary(sections))
        assertEquals("Overdue by 1h", ReminderFormat.schedule(reminders[0], now, zone))
        assertEquals("14:00 · In 4h", ReminderFormat.schedule(reminders[1], now, zone))
        assertEquals("No date", ReminderFormat.schedule(reminders[4], now, zone))
    }

    @Test
    fun completedDayGroupsOrderNewestFirstAndFormatLabelsAcrossYearBoundary() {
        val zone = ZoneOffset.UTC

        fun makeEntry(id: String, title: String, completedAtRaw: String?): CompletedEntry {
            val tsv = ReminderTSVLine(
                id = id,
                due = "someday",
                title = title,
                meta = ReminderMeta(completedAt = completedAtRaw)
            )
            val instant = completedAtRaw?.let { ReminderTSVLine.parseDue(it, zone = zone) }
            return CompletedEntry(line = tsv.text, tsv = tsv, completedAt = instant)
        }

        // Case 1: Same year with intentionally unsorted input (oldest first + undated mixed in)
        val nowDec28 = Instant.parse("2026-12-28T15:00:00Z")
        val sameYearEntries = listOf(
            makeEntry("old-1", "Earlier undated", null),
            makeEntry("dec26", "Boxing day task", "2026-12-26 11:00"),
            makeEntry("dec27", "Water the plants", "2026-12-27 18:05"),
            makeEntry("dec28-am", "Call the dentist", "2026-12-28 10:12"),
            makeEntry("dec28-pm", "Ship release 2.4", "2026-12-28 12:41")
        )

        val groups = CompletedDayGroup.group(sameYearEntries, now = nowDec28, zone = zone)
        assertEquals(
            listOf("Today", "Yesterday", "Saturday, Dec 26", "Earlier"),
            groups.map { it.title }
        )
        // Within Today, newest entry comes first
        assertEquals(
            listOf("Ship release 2.4", "Call the dentist"),
            groups[0].entries.map { it.title }
        )

        // Case 2: Year boundary (now = Jan 2, 2027) -> previous-year dates include year
        val nowJan2 = Instant.parse("2027-01-02T10:00:00Z")
        val boundaryEntries = listOf(
            makeEntry("y2025", "Old 2025 task", "2025-11-15 09:00"),
            makeEntry("y2026-dec31", "New Year's Eve wrap-up", "2026-12-31 23:30"),
            makeEntry("y2027-jan01", "Jan 1 task", "2027-01-01 12:00"),
            makeEntry("y2027-jan02", "Jan 2 task", "2027-01-02 08:00")
        )
        val boundaryGroups = CompletedDayGroup.group(boundaryEntries, now = nowJan2, zone = zone)
        assertEquals(
            listOf("Today", "Yesterday", "Thursday, Dec 31, 2026", "Saturday, Nov 15, 2025"),
            boundaryGroups.map { it.title }
        )

        // Case 3: New Year's Day (now = Jan 1, 2027) -> Dec 31, 2026 is "Yesterday", Dec 30 has year
        val nowJan1 = Instant.parse("2027-01-01T10:00:00Z")
        val newYearsEntries = listOf(
            makeEntry("y2026-dec30", "Dec 30 task", "2026-12-30 14:00"),
            makeEntry("y2026-dec31", "Dec 31 task", "2026-12-31 22:00"),
            makeEntry("y2027-jan01", "Jan 1 task", "2027-01-01 09:00")
        )
        val newYearsGroups = CompletedDayGroup.group(newYearsEntries, now = nowJan1, zone = zone)
        assertEquals(
            listOf("Today", "Yesterday", "Wednesday, Dec 30, 2026"),
            newYearsGroups.map { it.title }
        )
    }

    @Test
    fun markdownInlineParsesFormattingLinksAndBareUrls() {
        val colors = MarkdownInlineColors(Color.Black, Color.Blue, Color.DarkGray, Color.LightGray)
        val parsed = MarkdownInline.parse(
            "Check **bold**, _italic_, ~~old~~, `foo_bar`, [PR](https://example.com/pr) and https://linear.app.",
            colors
        )
        assertEquals("Check bold, italic, old, foo_bar, PR and https://linear.app.", parsed.text)
        val links = parsed.getLinkAnnotations(0, parsed.length)
        assertEquals(2, links.size)
        assertEquals("https://example.com/pr", (links[0].item as androidx.compose.ui.text.LinkAnnotation.Url).url)
        assertEquals("https://linear.app", (links[1].item as androidx.compose.ui.text.LinkAnnotation.Url).url)
    }
}
