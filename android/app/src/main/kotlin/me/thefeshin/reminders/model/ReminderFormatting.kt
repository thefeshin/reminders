package me.thefeshin.reminders.model

import me.thefeshin.reminders.core.CompletedEntry
import me.thefeshin.reminders.core.Reminder
import me.thefeshin.reminders.core.ReminderLine
import java.time.DayOfWeek
import java.time.Duration
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.Locale
import kotlin.math.abs
import kotlin.math.ceil

data class ReminderSection(
    val id: String,
    val title: String,
    val isDue: Boolean,
    val reminders: List<Reminder>
) {
    companion object {
        fun group(
            reminders: List<Reminder>,
            now: Instant,
            zone: ZoneId = ZoneId.systemDefault()
        ): List<ReminderSection> {
            val due = mutableListOf<Reminder>()
            val dated = mutableListOf<Pair<Reminder, Instant>>()
            val unparseable = mutableListOf<Reminder>()

            for (reminder in reminders) {
                val dueDate = reminder.dueDate
                if (reminder.isDue(now)) {
                    due.add(reminder)
                } else if (dueDate != null) {
                    dated.add(reminder to dueDate)
                } else {
                    unparseable.add(reminder)
                }
            }

            val result = mutableListOf<ReminderSection>()
            if (due.isNotEmpty()) {
                result.add(ReminderSection(id = "due", title = "Due", isDue = true, reminders = due))
            }

            dated.sortBy { it.second }
            for ((reminder, date) in dated) {
                val days = ReminderFormat.calendarDayDiff(from = now, to = date, zone = zone)
                val (id, title) = when (days) {
                    0 -> "today" to "Today"
                    1 -> "tomorrow" to "Tomorrow"
                    else -> "day-${ReminderFormat.isoDay(date, zone)}" to
                        ReminderFormat.sectionDay(date, relativeTo = now, zone = zone)
                }
                val last = result.lastOrNull()
                if (last != null && last.id == id) {
                    result[result.lastIndex] = last.copy(reminders = last.reminders + reminder)
                } else {
                    result.add(
                        ReminderSection(
                            id = id,
                            title = title,
                            isDue = false,
                            reminders = listOf(reminder)
                        )
                    )
                }
            }

            if (unparseable.isNotEmpty()) {
                result.add(
                    ReminderSection(
                        id = "later",
                        title = "Later",
                        isDue = false,
                        reminders = unparseable
                    )
                )
            }
            return result
        }
    }
}

data class CompletedDayGroup(
    val id: String,
    val title: String,
    val entries: List<CompletedEntry>
) {
    companion object {
        fun group(
            entries: List<CompletedEntry>,
            now: Instant,
            zone: ZoneId = ZoneId.systemDefault()
        ): List<CompletedDayGroup> {
            // Sort newest-first (parseable completedAt descending, undated last), preserving
            // relative order for ties so callers get consistent descending day & entry order.
            val sorted = entries.withIndex().sortedWith { a, b ->
                val l = a.value.completedAt
                val r = b.value.completedAt
                when {
                    l != null && r != null -> {
                        val cmp = r.compareTo(l)
                        if (cmp != 0) cmp else a.index.compareTo(b.index)
                    }
                    l != null -> -1
                    r != null -> 1
                    else -> a.index.compareTo(b.index)
                }
            }.map { it.value }

            val result = mutableListOf<CompletedDayGroup>()
            for (entry in sorted) {
                val id = entry.completedAt?.let { "day-${ReminderFormat.isoDay(it, zone)}" } ?: "earlier"
                val title = ReminderFormat.completedDayTitle(entry.completedAt, relativeTo = now, zone = zone)
                val last = result.lastOrNull()
                if (last != null && last.id == id) {
                    result[result.lastIndex] = last.copy(entries = last.entries + entry)
                } else {
                    result.add(CompletedDayGroup(id = id, title = title, entries = listOf(entry)))
                }
            }
            return result
        }
    }
}

fun Reminder.isWithin24Hours(now: Instant): Boolean {
    val date = dueDate ?: return false
    if (isDue(now)) return false
    return Duration.between(now, date).seconds < 24L * 3600L
}

/**
 * Date/time and agenda copy formatters matching iPhone's `Format` (`ios/WorkReminders/ReminderCore.swift`).
 */
object ReminderFormat {
    private val clock24 = DateTimeFormatter.ofPattern("HH:mm", Locale.US)
    private val weekdayOnly = DateTimeFormatter.ofPattern("EEEE", Locale.US)
    private val monthDayOnly = DateTimeFormatter.ofPattern("MMMM d", Locale.US)
    private val sectionDaySameYear = DateTimeFormatter.ofPattern("EEEE, MMM d", Locale.US)
    private val sectionDayWithYear = DateTimeFormatter.ofPattern("EEEE, MMM d, yyyy", Locale.US)
    private val shortWeekdayClock = DateTimeFormatter.ofPattern("EEE HH:mm", Locale.US)
    private val shortMonthDayClock = DateTimeFormatter.ofPattern("MMM d, HH:mm", Locale.US)
    private val shortMonthDayWithYearClock = DateTimeFormatter.ofPattern("MMM d, yyyy HH:mm", Locale.US)
    private val isoDayFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd", Locale.US)
    private val pickerDateSameYear = DateTimeFormatter.ofPattern("EEE, MMM d", Locale.US)
    private val pickerDateWithYear = DateTimeFormatter.ofPattern("EEE, MMM d, yyyy", Locale.US)

    fun weekday(instant: Instant, zone: ZoneId = ZoneId.systemDefault()): String =
        weekdayOnly.format(instant.atZone(zone))

    fun monthDay(instant: Instant, zone: ZoneId = ZoneId.systemDefault()): String =
        monthDayOnly.format(instant.atZone(zone))

    fun compactHeaderDate(instant: Instant, zone: ZoneId = ZoneId.systemDefault()): String =
        sectionDaySameYear.format(instant.atZone(zone))

    fun isoDay(instant: Instant, zone: ZoneId = ZoneId.systemDefault()): String =
        isoDayFormatter.format(instant.atZone(zone))

    fun clock(instant: Instant, zone: ZoneId = ZoneId.systemDefault()): String =
        clock24.format(instant.atZone(zone))

    fun pickerDate(instant: Instant, relativeTo: Instant, zone: ZoneId = ZoneId.systemDefault()): String {
        val target = instant.atZone(zone)
        val ref = relativeTo.atZone(zone)
        return if (target.year == ref.year) {
            pickerDateSameYear.format(target)
        } else {
            pickerDateWithYear.format(target)
        }
    }

    fun sectionDay(instant: Instant, relativeTo: Instant, zone: ZoneId = ZoneId.systemDefault()): String {
        val target = instant.atZone(zone)
        val ref = relativeTo.atZone(zone)
        return if (target.year == ref.year) {
            sectionDaySameYear.format(target)
        } else {
            sectionDayWithYear.format(target)
        }
    }

    fun composerDate(instant: Instant, relativeTo: Instant, zone: ZoneId = ZoneId.systemDefault()): String {
        val day = sectionDay(instant, relativeTo = relativeTo, zone = zone)
        val time = clock24.format(instant.atZone(zone))
        return "$day · $time"
    }

    fun agendaSummary(sections: List<ReminderSection>): String {
        var dueCount = 0
        var upcomingCount = 0
        for (section in sections) {
            if (section.isDue) {
                dueCount += section.reminders.size
            } else {
                upcomingCount += section.reminders.size
            }
        }
        return agendaSummary(due = dueCount, upcoming = upcomingCount)
    }

    fun agendaSummary(due: Int, upcoming: Int): String = when {
        due == 0 && upcoming == 0 -> "Nothing scheduled"
        upcoming == 0 -> "$due due"
        due == 0 -> "$upcoming upcoming"
        else -> "$due due · $upcoming upcoming"
    }

    fun schedule(
        reminder: Reminder,
        now: Instant,
        zone: ZoneId = ZoneId.systemDefault()
    ): String {
        val date = reminder.dueDate
            ?: return if (reminder.dueRaw == ReminderLine.UNDATED_DUE) "No date" else reminder.dueRaw
        if (!date.isAfter(now)) {
            val elapsedSeconds = Duration.between(date, now).seconds.coerceAtLeast(0L)
            return overdueText(elapsedSeconds)
        }
        val time = clock24.format(date.atZone(zone))
        val remainingMillis = Duration.between(now, date).toMillis().coerceAtLeast(0L)
        val remainingSeconds = remainingMillis / 1000.0
        val mins = maxOf(1, ceil(remainingSeconds / 60.0).toInt())
        val relative = when {
            mins < 60 -> "In ${mins}m"
            remainingSeconds < 24.0 * 3600.0 -> {
                val hours = maxOf(1, (remainingSeconds / 3600.0).toInt())
                "In ${hours}h"
            }
            else -> {
                val days = maxOf(1, calendarDayDiff(from = now, to = date, zone = zone))
                if (days == 1) "In 1 day" else "In $days days"
            }
        }
        return "$time · $relative"
    }

    fun overdueText(elapsedSeconds: Long): String {
        val mins = maxOf(0L, elapsedSeconds / 60L)
        return when {
            mins < 1L -> "Due now"
            mins < 60L -> "Overdue by ${mins}m"
            mins < 24L * 60L -> "Overdue by ${mins / 60L}h"
            else -> "Overdue by ${mins / (24L * 60L)}d"
        }
    }

    fun calendarDayDiff(
        from: Instant,
        to: Instant,
        zone: ZoneId = ZoneId.systemDefault()
    ): Int {
        val a = from.atZone(zone).toLocalDate()
        val b = to.atZone(zone).toLocalDate()
        return ChronoUnit.DAYS.between(a, b).toInt()
    }

    fun completedDayTitle(
        completedAt: Instant?,
        relativeTo: Instant,
        zone: ZoneId = ZoneId.systemDefault()
    ): String {
        if (completedAt == null) return "Earlier"
        return when (calendarDayDiff(from = relativeTo, to = completedAt, zone = zone)) {
            0 -> "Today"
            -1 -> "Yesterday"
            else -> sectionDay(completedAt, relativeTo = relativeTo, zone = zone)
        }
    }

    fun completedCaption(
        entry: CompletedEntry,
        relativeTo: Instant,
        zone: ZoneId = ZoneId.systemDefault()
    ): String {
        val completedPart = entry.completedAt?.let {
            "Completed ${clock24.format(it.atZone(zone))}"
        } ?: "Completed"

        val dueRaw = entry.tsv.due
        if (dueRaw.isEmpty() || dueRaw == ReminderLine.UNDATED_DUE) {
            return completedPart
        }

        val dueDate = entry.dueDate(zone)
        val duePart = if (dueDate != null) {
            val reference = entry.completedAt ?: relativeTo
            val dayDiff = abs(calendarDayDiff(from = reference, to = dueDate, zone = zone))
            val zdtDue = dueDate.atZone(zone)
            val zdtNow = relativeTo.atZone(zone)
            when {
                dayDiff <= 6 -> "was due ${shortWeekdayClock.format(zdtDue)}"
                zdtDue.year == zdtNow.year -> "was due ${shortMonthDayClock.format(zdtDue)}"
                else -> "was due ${shortMonthDayWithYearClock.format(zdtDue)}"
            }
        } else {
            "was due $dueRaw"
        }
        return "$completedPart · $duePart"
    }

    // MARK: - Composer When Presets (matching ReminderComposerView.swift)

    fun laterTodayDate(now: Instant, zone: ZoneId = ZoneId.systemDefault()): Instant? {
        val nowZdt = now.atZone(zone)
        val target = nowZdt.plusHours(1)
        if (target.toLocalDate() != nowZdt.toLocalDate()) return null

        val totalMinutes = target.hour * 60 + target.minute + if (target.second > 0 || target.nano > 0) 1 else 0
        val roundedMinutes = ((totalMinutes + 14) / 15) * 15
        if (roundedMinutes > 23 * 60 + 45) return null

        val local = LocalDateTime.of(
            nowZdt.toLocalDate(),
            java.time.LocalTime.of(roundedMinutes / 60, roundedMinutes % 60)
        )
        return ZonedDateTime.of(local, zone).toInstant()
    }

    fun tomorrowDate(now: Instant, zone: ZoneId = ZoneId.systemDefault()): Instant {
        val tomorrow = now.atZone(zone).toLocalDate().plusDays(1)
        return ZonedDateTime.of(tomorrow, java.time.LocalTime.of(9, 0), zone).toInstant()
    }

    fun nextWeekDate(now: Instant, zone: ZoneId = ZoneId.systemDefault()): Instant {
        val today = now.atZone(zone).toLocalDate()
        val currentIso = today.dayOfWeek.value // 1=Mon .. 7=Sun
        val daysUntilMonday = (8 - currentIso) % 7
        val delta = if (daysUntilMonday == 0) 7L else daysUntilMonday.toLong()
        val nextMonday = today.plusDays(delta)
        return ZonedDateTime.of(nextMonday, java.time.LocalTime.of(9, 0), zone).toInstant()
    }
}
