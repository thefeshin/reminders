package me.thefeshin.reminders.alerts

import me.thefeshin.reminders.core.ReminderLine
import me.thefeshin.reminders.core.ReminderMeta
import me.thefeshin.reminders.core.ReminderParser
import me.thefeshin.reminders.core.ReminderTSVLine
import me.thefeshin.reminders.core.RepeatRule
import me.thefeshin.reminders.core.RepeatUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset

class AlertPlannerTest {

    private val utc: ZoneId = ZoneOffset.UTC
    private val now: Instant = Instant.parse("2026-12-28T10:00:00Z")

    private fun parse(vararg lines: String, zone: ZoneId = utc) =
        ReminderParser.parseReminders(from = lines.joinToString("\n"), zone = zone)

    @Test
    fun plannerRespectsHorizonAndIgnoresUndatedOrFreeText() {
        val tsv = listOf(
            "soon\t2026-12-28 11:30\tStandup\tFirst line ;; Second line",
            "edge\t2027-02-26 10:00\tExact 60 day edge",
            "beyond\t2027-02-26 10:01\tPast horizon",
            "undated\tsomeday\tSomeday task",
            "freetext\tnext quarter\tFree text task",
            "due-now\t2026-12-28 10:00\tExact now is missed",
            "overdue\t2026-12-28 08:00\tMissed morning task"
        )
        val reminders = parse(*tsv.toTypedArray())
        val plan = AlertPlanner.plan(
            reminders = reminders,
            now = now,
            profile = AlertProfile(
                style = AlertStyle.SOUND_AND_VIBRATION,
                sound = AlertSound.CHIME,
                ringWhenSilent = false
            )
        )

        assertEquals(listOf("soon", "edge"), plan.alarms.map { it.reminderId })
        assertEquals("First line", plan.alarms.first().notesFirstLine)
        assertFalse(plan.alarms.first().useAlarmClock)
        assertEquals(listOf("overdue", "due-now"), plan.missed.map { it.id })
    }

    @Test
    fun ringWhenSilentSetsUseAlarmClockOnPlannedAlarms() {
        val reminders = parse("r1\t2026-12-28 11:00\tUrgent call")
        val plan = AlertPlanner.plan(
            reminders = reminders,
            now = now,
            profile = AlertProfile(
                style = AlertStyle.SOUND_ONLY,
                sound = AlertSound.ALARM,
                ringWhenSilent = true
            )
        )
        assertEquals(1, plan.alarms.size)
        assertTrue(plan.alarms.first().useAlarmClock)
    }

    @Test
    fun requestCodesAreStableAndDependOnIdAndDue() {
        val a1 = AlertPlanner.requestCodeFor("standup-1", "2026-12-28 11:00")
        val a2 = AlertPlanner.requestCodeFor("standup-1", "2026-12-28 11:00")
        val b = AlertPlanner.requestCodeFor("standup-1", "2026-12-29 11:00")
        val c = AlertPlanner.requestCodeFor("standup-2", "2026-12-28 11:00")

        assertEquals(a1, a2)
        assertNotEquals(a1, b)
        assertNotEquals(a1, c)
        assertTrue(a1 >= 1000)
        assertTrue(b >= 1000)
        assertTrue(c >= 1000)
    }

    @Test
    fun repeatAdvanceAfterMarkDoneProducesNewDueAndRequestCode() {
        val line = ReminderLine.make(
            id = "daily-1",
            dueRaw = "2026-12-28 09:00",
            title = "Daily review",
            notes = "Check queue",
            meta = ReminderMeta(repeatRule = RepeatRule(RepeatUnit.DAY, 1))
        )
        val originalTsv = ReminderTSVLine.parse(line)!!
        val advanced = originalTsv.advancedForCompletion(now = now, zone = utc)!!

        val beforePlan = AlertPlanner.plan(
            reminders = parse(line),
            now = Instant.parse("2026-12-28T08:00:00Z"),
            profile = AlertProfile.DEFAULT
        )
        val afterPlan = AlertPlanner.plan(
            reminders = parse(advanced.line.text),
            now = now,
            profile = AlertProfile.DEFAULT
        )

        assertEquals(1, beforePlan.alarms.size)
        assertEquals(1, afterPlan.alarms.size)
        assertEquals("2026-12-29 09:00", afterPlan.alarms.first().dueRaw)
        assertNotEquals(beforePlan.alarms.first().requestCode, afterPlan.alarms.first().requestCode)
    }

    @Test
    fun removalCancelsPlannedAlarmsAndStaleSnoozes() {
        val before = parse(
            "a\t2026-12-28 11:00\tKeep me",
            "b\t2026-12-28 12:00\tDelete me"
        )
        val after = parse("a\t2026-12-28 11:00\tKeep me")

        val planBefore = AlertPlanner.plan(before, now, AlertProfile.DEFAULT)
        val planAfter = AlertPlanner.plan(after, now, AlertProfile.DEFAULT)

        val toCancel = planBefore.alarms.map { it.requestCode }.toSet() -
            planAfter.alarms.map { it.requestCode }.toSet()
        assertEquals(setOf(AlertPlanner.requestCodeFor("b", "2026-12-28 12:00")), toCancel)

        val snoozes = listOf(
            ActiveSnooze("a", "2026-12-28 11:00", now.plus(Duration.ofMinutes(10)), 2001),
            ActiveSnooze("b", "2026-12-28 12:00", now.plus(Duration.ofMinutes(10)), 2002),
            ActiveSnooze("a", "2026-12-28 11:00", now.minusSeconds(1), 2003)
        )
        val stale = AlertPlanner.staleSnoozes(snoozes, after, now)
        assertEquals(setOf(2002, 2003), stale.map { it.requestCode }.toSet())
    }

    @Test
    fun timeZoneChangeReplansTriggerInstantForSameWallClockDue() {
        val rawLine = "tz-1\t2026-12-28 15:00\tCall team"
        val berlin = ZoneId.of("Europe/Berlin") // UTC+1 in December
        val newYork = ZoneId.of("America/New_York") // UTC-5 in December

        val berlinPlan = AlertPlanner.plan(
            reminders = parse(rawLine, zone = berlin),
            now = now,
            profile = AlertProfile.DEFAULT
        )
        val nyPlan = AlertPlanner.plan(
            reminders = parse(rawLine, zone = newYork),
            now = now,
            profile = AlertProfile.DEFAULT
        )

        assertEquals(Instant.parse("2026-12-28T14:00:00Z"), berlinPlan.alarms.first().triggerAt)
        assertEquals(Instant.parse("2026-12-28T20:00:00Z"), nyPlan.alarms.first().triggerAt)
        assertEquals(berlinPlan.alarms.first().requestCode, nyPlan.alarms.first().requestCode)
    }

    @Test
    fun notifiedStateSuppressesOnlyMatchingIdAndDue() {
        val reminders = parse(
            "r1\t2026-12-28 09:00\tAlready notified overdue",
            "r2\t2026-12-28 09:30\tMissed overdue",
            "r3\t2026-12-28 11:00\tAlready notified future",
            "r4\t2026-12-28 12:00\tFuture with stale notified entry"
        )
        val notified = setOf(
            NotifiedLedger.key("r1", "2026-12-28 09:00"),
            NotifiedLedger.key("r3", "2026-12-28 11:00"),
            NotifiedLedger.key("r4", "2026-12-28 08:00") // different dueRaw -> must NOT suppress
        )

        val plan = AlertPlanner.plan(
            reminders = reminders,
            now = now,
            profile = AlertProfile.DEFAULT,
            notifiedEntries = notified
        )

        assertEquals(listOf("r4"), plan.alarms.map { it.reminderId })
        assertEquals(listOf("r2"), plan.missed.map { it.id })

        val pruned = NotifiedLedger.prunedForReminders(notified, reminders)
        assertTrue(NotifiedLedger.matches("r1", "2026-12-28 09:00", pruned))
        assertTrue(NotifiedLedger.matches("r3", "2026-12-28 11:00", pruned))
        assertFalse(NotifiedLedger.matches("r4", "2026-12-28 08:00", pruned))
    }

    @Test
    fun channelIdDerivationCoversAllStylesAndCleansUpObsoleteChannels() {
        val soundVibChime = AlertProfile(AlertStyle.SOUND_AND_VIBRATION, AlertSound.CHIME, false)
        val soundOnlyChime = AlertProfile(AlertStyle.SOUND_ONLY, AlertSound.CHIME, false)
        val soundOnlyBell = AlertProfile(AlertStyle.SOUND_ONLY, AlertSound.BELL, false)
        val vibrateChime = AlertProfile(AlertStyle.VIBRATE_ONLY, AlertSound.CHIME, false)
        val vibrateBell = AlertProfile(AlertStyle.VIBRATE_ONLY, AlertSound.BELL, false)
        val silent = AlertProfile(AlertStyle.SILENT, AlertSound.ALARM, false)

        assertEquals("wr_reminders_soundAndVibration_chime", AlertChannelSpec.channelIdFor(soundVibChime))
        assertEquals("wr_reminders_soundOnly_chime", AlertChannelSpec.channelIdFor(soundOnlyChime))
        assertEquals("wr_reminders_soundOnly_bell", AlertChannelSpec.channelIdFor(soundOnlyBell))
        assertEquals("wr_reminders_vibrateOnly_none", AlertChannelSpec.channelIdFor(vibrateChime))
        assertEquals(AlertChannelSpec.channelIdFor(vibrateChime), AlertChannelSpec.channelIdFor(vibrateBell))
        assertEquals("wr_reminders_silent_none", AlertChannelSpec.channelIdFor(silent))

        val soundOnlySpec = AlertChannelSpec.from(soundOnlyChime)
        assertTrue(soundOnlySpec.enableSound)
        assertFalse(soundOnlySpec.enableVibration)
        assertEquals(AlertSound.CHIME, soundOnlySpec.sound)
        assertTrue(soundOnlySpec.isHighPriority)

        val silentSpec = AlertChannelSpec.from(silent)
        assertFalse(silentSpec.enableSound)
        assertFalse(silentSpec.enableVibration)
        assertNull(silentSpec.sound)
        assertFalse(silentSpec.isHighPriority)

        val obsolete = AlertChannelSpec.obsoleteChannelIds(
            existingChannelIds = listOf(
                "wr_reminders_soundAndVibration_default",
                "wr_reminders_soundOnly_chime",
                AlertChannelSpec.ALARM_FULLSCREEN_CHANNEL_ID
            ),
            activeChannelId = "wr_reminders_soundOnly_chime"
        )
        assertEquals(listOf("wr_reminders_soundAndVibration_default"), obsolete)
    }

    @Test
    fun missedAlertBatchingProducesSingleCombinedSummary() {
        assertNull(AlertPlanner.buildMissedAlertSummary(emptyList()))

        val one = parse("a\t2026-12-28 08:00\tTake meds")
        val singleSummary = AlertPlanner.buildMissedAlertSummary(one)!!
        assertEquals(1, singleSummary.count)
        assertEquals("1 reminder came due", singleSummary.title)
        assertEquals("Take meds", singleSummary.body)
        assertEquals("a", singleSummary.singleReminderId)

        val two = parse(
            "a\t2026-12-28 08:00\tTake meds",
            "b\t2026-12-28 09:00\tSend report"
        )
        val twoSummary = AlertPlanner.buildMissedAlertSummary(two)!!
        assertEquals(2, twoSummary.count)
        assertEquals("2 reminders came due", twoSummary.title)
        assertEquals("Take meds, Send report", twoSummary.body)
        assertNull(twoSummary.singleReminderId)

        val five = parse(
            "1\t2026-12-28 05:00\tFirst",
            "2\t2026-12-28 06:00\tSecond",
            "3\t2026-12-28 07:00\tThird",
            "4\t2026-12-28 08:00\tFourth",
            "5\t2026-12-28 09:00\tFifth"
        )
        val fiveSummary = AlertPlanner.buildMissedAlertSummary(five)!!
        assertEquals(5, fiveSummary.count)
        assertEquals("5 reminders came due", fiveSummary.title)
        assertEquals("First, Second, Third and 2 more", fiveSummary.body)
        assertEquals(5, fiveSummary.lines.size)
    }
}
