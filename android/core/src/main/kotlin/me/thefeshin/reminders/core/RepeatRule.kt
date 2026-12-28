package me.thefeshin.reminders.core

import java.time.DateTimeException
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime

/**
 * Helpers for ISO-8601 weekday weekend sets (`1` = Monday … `7` = Sunday).
 *
 * Implements `docs/FORMAT.md` §5.2 (`WeekendDays`).
 */
public object WeekendDays {
    /**
     * Toggles [isoDay] in [current] while enforcing the 1…6 day invariant (never 0 or all 7).
     */
    public fun toggling(isoDay: Int, current: List<Int>): List<Int> {
        if (isoDay !in 1..7) return current
        val set = current.filter { it in 1..7 }.toMutableSet()
        if (isoDay in set) {
            if (set.size <= 1) return set.sorted()
            set.remove(isoDay)
        } else {
            if (set.size >= 6) return set.sorted()
            set.add(isoDay)
        }
        return set.sorted()
    }
}

/**
 * Repeat recurrence unit (`docs/FORMAT.md` §5.1).
 */
public enum class RepeatUnit(public val wireValue: String) {
    DAY("day"),
    WEEK("week"),
    MONTH("month"),
    YEAR("year"),
    WEEKDAY("weekday");

    public companion object {
        public fun fromWireValue(raw: String): RepeatUnit? =
            entries.firstOrNull { it.wireValue == raw }
    }
}

/**
 * Recurrence rule attached to a reminder's metadata.
 *
 * Implements `docs/FORMAT.md` §5 (`RepeatRule`): units, `every`, custom ISO `weekend` days
 * for [RepeatUnit.WEEKDAY], [shortLabel], and DST-/calendar-safe [nextDue] calculation.
 */
public class RepeatRule private constructor(
    public val unit: RepeatUnit,
    public val every: Int,
    /**
     * Optional non-default weekend days (ISO weekdays `1` = Monday … `7` = Sunday,
     * strictly ascending, unique, 1…6 entries) for [RepeatUnit.WEEKDAY].
     * Stored as `null` when equal to `[6, 7]` (Sat & Sun) or for non-weekday units.
     */
    public val weekend: List<Int>?
) {
    public val effectiveWeekend: List<Int>
        get() = weekend ?: DEFAULT_WEEKEND

    /**
     * Human-readable short label (`docs/FORMAT.md` §5.3).
     */
    public val shortLabel: String
        get() = when (unit) {
            RepeatUnit.WEEKDAY -> "Weekdays"
            RepeatUnit.DAY -> if (every == 1) "Daily" else "Every $every days"
            RepeatUnit.WEEK -> if (every == 1) "Weekly" else "Every $every weeks"
            RepeatUnit.MONTH -> if (every == 1) "Monthly" else "Every $every months"
            RepeatUnit.YEAR -> if (every == 1) "Yearly" else "Every $every years"
        }

    /**
     * Returns the first occurrence strictly after [now], always advancing from the
     * original [due] on the proleptic Gregorian calendar in [zone] (`docs/FORMAT.md` §5.4).
     *
     * DST resolution follows `docs/FORMAT.md` §2.6 & §5.4.3:
     * - Spring-forward gaps shift forward by the gap duration for that occurrence only.
     * - Fall-back overlaps resolve to the earlier (pre-transition) instant.
     */
    public fun nextDue(
        after: Instant,
        now: Instant,
        zone: ZoneId = ZoneId.systemDefault()
    ): Instant {
        val baseLocal = after.atZone(zone).toLocalDateTime()

        if (unit == RepeatUnit.WEEKDAY) {
            val weekendSet = effectiveWeekend.toHashSet()
            for (step in 1L..MAX_STEPS) {
                val candidateZdt = try {
                    ZonedDateTime.of(baseLocal.plusDays(step), zone)
                } catch (_: DateTimeException) {
                    break
                }
                val candidate = candidateZdt.toInstant()
                if (candidate.isAfter(now) && candidateZdt.dayOfWeek.value !in weekendSet) {
                    return candidate
                }
            }
            val nowLocal = now.atZone(zone).toLocalDateTime()
            for (step in 1L..14L) {
                val candidateZdt = try {
                    ZonedDateTime.of(nowLocal.plusDays(step), zone)
                } catch (_: DateTimeException) {
                    continue
                }
                if (candidateZdt.dayOfWeek.value !in weekendSet) {
                    return candidateZdt.toInstant()
                }
            }
            return now.plusSeconds(86_400L)
        }

        val multiplier: Long = when (unit) {
            RepeatUnit.DAY -> every.toLong()
            RepeatUnit.WEEK -> every.toLong() * 7L
            RepeatUnit.MONTH -> every.toLong()
            RepeatUnit.YEAR -> every.toLong()
            RepeatUnit.WEEKDAY -> 1L
        }

        for (k in 1L..MAX_STEPS) {
            val delta = try {
                Math.multiplyExact(k, multiplier)
            } catch (_: ArithmeticException) {
                break
            }
            val candidateLocal = try {
                when (unit) {
                    RepeatUnit.DAY, RepeatUnit.WEEK, RepeatUnit.WEEKDAY -> baseLocal.plusDays(delta)
                    RepeatUnit.MONTH -> baseLocal.plusMonths(delta)
                    RepeatUnit.YEAR -> baseLocal.plusYears(delta)
                }
            } catch (_: DateTimeException) {
                break
            }
            val candidate = ZonedDateTime.of(candidateLocal, zone).toInstant()
            if (candidate.isAfter(now)) {
                return candidate
            }
        }

        val nowLocal = now.atZone(zone).toLocalDateTime()
        return try {
            val fallbackLocal = when (unit) {
                RepeatUnit.DAY, RepeatUnit.WEEK, RepeatUnit.WEEKDAY -> nowLocal.plusDays(multiplier)
                RepeatUnit.MONTH -> nowLocal.plusMonths(multiplier)
                RepeatUnit.YEAR -> nowLocal.plusYears(multiplier)
            }
            ZonedDateTime.of(fallbackLocal, zone).toInstant()
        } catch (_: DateTimeException) {
            now.plusSeconds(86_400L)
        }
    }

    internal fun toMetaJsonValue(): MetaJsonValue.ObjectValue {
        val map = LinkedHashMap<String, MetaJsonValue>(3)
        map["every"] = MetaJsonValue.IntValue(every.toLong())
        map["unit"] = MetaJsonValue.StringValue(unit.wireValue)
        if (unit == RepeatUnit.WEEKDAY && weekend != null && weekend != DEFAULT_WEEKEND) {
            map["weekend"] = MetaJsonValue.ArrayValue(weekend.map { MetaJsonValue.IntValue(it.toLong()) })
        }
        return MetaJsonValue.ObjectValue(map)
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is RepeatRule) return false
        return unit == other.unit && every == other.every && weekend == other.weekend
    }

    override fun hashCode(): Int {
        var result = unit.hashCode()
        result = 31 * result + every
        result = 31 * result + (weekend?.hashCode() ?: 0)
        return result
    }

    override fun toString(): String =
        "RepeatRule(unit=$unit, every=$every, weekend=$weekend)"

    public companion object {
        public val DEFAULT_WEEKEND: List<Int> = listOf(6, 7)
        private const val MAX_STEPS: Long = 100_000L

        /**
         * Programmatic constructor (`docs/FORMAT.md` §5.1–§5.2):
         * normalizes `every` to `1` for [RepeatUnit.WEEKDAY] or `max(1, every)` otherwise,
         * and sanitizes [weekend] (sorts, deduplicates, filters `1..7`, requires 1…6 days,
         * collapses `[6, 7]` to `null`, ignores for non-weekday units).
         */
        public operator fun invoke(
            unit: RepeatUnit,
            every: Int = 1,
            weekend: List<Int>? = null
        ): RepeatRule {
            val normalizedEvery = if (unit == RepeatUnit.WEEKDAY) 1 else maxOf(1, every)
            val normalizedWeekend = if (unit == RepeatUnit.WEEKDAY) sanitizedWeekend(weekend) else null
            return RepeatRule(unit, normalizedEvery, normalizedWeekend)
        }

        internal fun fromDecoded(unit: RepeatUnit, every: Int, strictWeekend: List<Int>?): RepeatRule {
            val normalizedEvery = if (unit == RepeatUnit.WEEKDAY) 1 else every
            val normalizedWeekend = if (unit == RepeatUnit.WEEKDAY) strictWeekend else null
            return RepeatRule(unit, normalizedEvery, normalizedWeekend)
        }

        /**
         * Normalizes a programmatically supplied weekend list (`docs/FORMAT.md` §5.2).
         */
        public fun sanitizedWeekend(days: List<Int>?): List<Int>? {
            if (days == null) return null
            val uniqueSorted = days.filter { it in 1..7 }.distinct().sorted()
            if (uniqueSorted.isEmpty() || uniqueSorted.size > 6) return null
            return if (uniqueSorted == DEFAULT_WEEKEND) null else uniqueSorted
        }

        /**
         * Strictly validates a JSON-decoded weekend array per `docs/FORMAT.md` §5.2:
         * length `1..6`, values `1..7`, strictly ascending (no duplicates).
         * Collapses `[6, 7]` to `null`; returns `null` on any invalid array.
         */
        public fun parseStrictWeekend(days: List<Int>): List<Int>? {
            if (days.isEmpty() || days.size > 6) return null
            var prev = 0
            for (d in days) {
                if (d !in 1..7 || d <= prev) return null
                prev = d
            }
            return if (days == DEFAULT_WEEKEND) null else days.toList()
        }
    }
}
