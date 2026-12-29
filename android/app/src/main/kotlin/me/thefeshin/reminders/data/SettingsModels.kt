package me.thefeshin.reminders.data

import me.thefeshin.reminders.alerts.AlertProfile
import me.thefeshin.reminders.alerts.AlertSound
import me.thefeshin.reminders.alerts.AlertStyle
import me.thefeshin.reminders.core.RepeatRule
import me.thefeshin.reminders.core.RepeatUnit
import me.thefeshin.reminders.sync.SyncFolderConfig
import java.time.DayOfWeek
import java.time.format.TextStyle
import java.time.temporal.WeekFields
import java.util.Locale

enum class AppAppearance(val wireValue: String, val label: String) {
    SYSTEM("system", "System"),
    LIGHT("light", "Light"),
    DARK("dark", "Dark");

    companion object {
        fun fromWireValue(raw: String?): AppAppearance? =
            entries.firstOrNull { it.wireValue.equals(raw, ignoreCase = true) }
    }
}

enum class SwipeAction(val wireValue: String, val label: String) {
    MARK_DONE("markDone", "Mark Done"),
    DELETE("delete", "Delete"),
    EDIT("edit", "Edit"),
    NONE("none", "None");

    companion object {
        fun fromWireValue(raw: String?): SwipeAction? =
            entries.firstOrNull { it.wireValue == raw }
    }
}

data class AppSettings(
    val appearance: AppAppearance = AppAppearance.SYSTEM,
    val weekendDays: List<Int> = RepeatRule.DEFAULT_WEEKEND,
    val swipeEnabled: Boolean = true,
    val swipeLeftAction: SwipeAction = SwipeAction.DELETE,
    val swipeRightAction: SwipeAction = SwipeAction.MARK_DONE,
    val keepCompleted: Boolean = false,
    val alertStyle: AlertStyle = AlertStyle.SOUND_AND_VIBRATION,
    val alertSound: AlertSound = AlertSound.SYSTEM_DEFAULT,
    val ringWhenSilent: Boolean = false,
    val notificationsPrompted: Boolean = false,
    val syncFolder: SyncFolderConfig = SyncFolderConfig()
) {
    val alertProfile: AlertProfile
        get() = AlertProfile(
            style = alertStyle,
            sound = alertSound,
            ringWhenSilent = ringWhenSilent
        )
}

/**
 * Region-aware weekend defaults and localized weekday formatting matching the iPhone's
 * `WeekendDays` helpers (`ios/WorkReminders/Shared/ReminderMeta.swift`).
 */
object WeekendLocaleHelper {

    // CLDR supplementalData weekend regions for JVM fallback when Android ICU is unavailable.
    private val FRIDAY_ONLY_REGIONS = setOf("IR", "AF")
    private val FRIDAY_SATURDAY_REGIONS = setOf(
        "AE", "BH", "DZ", "EG", "IL", "IQ", "JO", "KW", "LY", "OM", "PS", "QA", "SA", "SD", "SY", "YE"
    )
    private val THURSDAY_FRIDAY_REGIONS = setOf<String>()
    private val SUNDAY_ONLY_REGIONS = setOf("GQ", "IN", "UG")

    /**
     * Detects the region's weekend days as sorted ISO weekday numbers (`1` = Monday … `7` = Sunday).
     * Uses Android ICU `Calendar.weekData` on Android devices, falling back to CLDR region tables
     * on pure JVM (unit tests) and `[6, 7]` (Sat & Sun) if indeterminate.
     */
    fun systemDefault(locale: Locale = Locale.getDefault()): List<Int> {
        detectViaAndroidIcu(locale)?.let { return it }
        return detectByRegionFallback(locale)
    }

    private fun detectViaAndroidIcu(locale: Locale): List<Int>? {
        return try {
            val calendarClass = Class.forName("android.icu.util.Calendar")
            val getInstance = calendarClass.getMethod("getInstance", Locale::class.java)
            val calendar = getInstance.invoke(null, locale) ?: return null
            val getWeekData = calendarClass.getMethod("getWeekData")
            val weekData = getWeekData.invoke(calendar) ?: return null
            val weekDataClass = weekData.javaClass
            val onset = weekDataClass.getField("weekendOnset").getInt(weekData)
            val cease = weekDataClass.getField("weekendCease").getInt(weekData)
            val onsetMillis = weekDataClass.getField("weekendOnsetMillis").getInt(weekData)
            val ceaseMillis = weekDataClass.getField("weekendCeaseMillis").getInt(weekData)
            // ICU weekday: 1=Sun, 2=Mon, ..., 7=Sat -> ISO: 1=Mon, ..., 7=Sun
            fun icuToIso(d: Int): Int = if (d == 1) 7 else (d - 1)
            if (onset !in 1..7 || cease !in 1..7) return null

            val days = mutableSetOf<Int>()
            var cur = onset
            // Walk inclusive from onset to cease (wrapping around 7 -> 1), skipping day boundaries
            // that are effectively 24:00 onset or 00:00 cease.
            repeat(7) {
                val isOnset = (cur == onset)
                val isCease = (cur == cease)
                val include = when {
                    isOnset && onsetMillis >= 86_400_000 -> false
                    isCease && ceaseMillis == 0 && !isOnset -> false
                    else -> true
                }
                if (include) {
                    days.add(icuToIso(cur))
                }
                if (cur == cease) return@repeat
                cur = if (cur == 7) 1 else cur + 1
            }
            val sorted = days.sorted()
            if (sorted.size in 1..6) sorted else null
        } catch (_: Throwable) {
            null
        }
    }

    internal fun detectByRegionFallback(locale: Locale): List<Int> {
        val country = locale.country.uppercase(Locale.ROOT)
        return when (country) {
            in FRIDAY_ONLY_REGIONS -> listOf(5)
            in FRIDAY_SATURDAY_REGIONS -> listOf(5, 6)
            in THURSDAY_FRIDAY_REGIONS -> listOf(4, 5)
            in SUNDAY_ONLY_REGIONS -> listOf(7)
            else -> RepeatRule.DEFAULT_WEEKEND
        }
    }

    /**
     * Returns all 7 ISO weekday numbers (`1` = Monday … `7` = Sunday), ordered starting
     * from the locale's first day of the week.
     */
    fun orderedWeekdays(locale: Locale = Locale.getDefault()): List<Int> {
        val firstIso = WeekFields.of(locale).firstDayOfWeek.value
        return (0 until 7).map { offset -> ((firstIso - 1 + offset) % 7) + 1 }
    }

    /**
     * Localized short weekday symbol (e.g., `"Mon"`, `"Fri"`) for an ISO weekday `1..7`.
     */
    fun shortSymbol(isoWeekday: Int, locale: Locale = Locale.getDefault()): String {
        if (isoWeekday !in 1..7) return ""
        return DayOfWeek.of(isoWeekday).getDisplayName(TextStyle.SHORT, locale)
    }

    /**
     * Formats `"Skips Fri"` or `"Skips Sat & Sun"` using localized short weekday symbols
     * in ascending ISO weekday order.
     */
    fun skipsCaption(weekend: List<Int>, locale: Locale = Locale.getDefault()): String {
        val sorted = weekend.filter { it in 1..7 }.distinct().sorted()
        val names = sorted.map { shortSymbol(it, locale) }
        if (names.isEmpty()) return ""
        val joined = when (names.size) {
            1 -> names[0]
            2 -> "${names[0]} & ${names[1]}"
            else -> "${names.dropLast(1).joinToString(", ")} & ${names.last()}"
        }
        return "Skips $joined"
    }
}

fun RepeatRule.skipsCaption(locale: Locale = Locale.getDefault()): String? {
    if (unit != RepeatUnit.WEEKDAY) return null
    return WeekendLocaleHelper.skipsCaption(effectiveWeekend, locale)
}
