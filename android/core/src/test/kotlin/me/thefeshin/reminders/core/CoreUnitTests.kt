package me.thefeshin.reminders.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotNull
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.nio.charset.CharacterCodingException
import java.time.ZoneId
import kotlin.random.Random

/**
 * Focused unit tests covering edges and properties beyond the shared golden fixtures:
 * - Strict UTF-8 / BOM / line-ending file codec
 * - Canonical JSON writer escaping & Unicode code-point key sorting
 * - RepeatRule constructor sanitization, WeekendDays toggling, DST winter-anchored overlap, century fallback
 * - `mutateReminderLine`, `ReminderMeta.isEmpty`, and ID generation invariants
 * - Seeded randomized round-trip property checks across lines, notes, and meta JSON
 */
class CoreUnitTests {

    @Test
    fun fileCodecStrictUtf8AndLineSplittingEdges() {
        // Strict UTF-8 rejects invalid sequences
        assertThrows(CharacterCodingException::class.java) {
            FileCodec.decodeUtf8Strict(byteArrayOf(0xFF.toByte(), 0xFE.toByte()))
        }
        assertThrows(CharacterCodingException::class.java) {
            // Truncated 3-byte UTF-8 sequence
            FileCodec.decodeUtf8Strict(byteArrayOf(0xE2.toByte(), 0x82.toByte()))
        }

        // encodeUtf8 never emits BOM
        val encoded = FileCodec.encodeUtf8("hello\n")
        assertFalse(
            encoded.size >= 3 &&
                encoded[0] == 0xEF.toByte() &&
                encoded[1] == 0xBB.toByte() &&
                encoded[2] == 0xBF.toByte()
        )

        // splitLines edge cases from FORMAT.md §1.3
        assertEquals(emptyList<String>(), FileCodec.splitLines(""))
        assertEquals(emptyList<String>(), FileCodec.splitLines("\uFEFF"))
        assertEquals(listOf(""), FileCodec.splitLines("\n"))
        assertEquals(listOf(""), FileCodec.splitLines("\r\n"))
        assertEquals(listOf(""), FileCodec.splitLines("\r"))
        assertEquals(listOf("a", "b"), FileCodec.splitLines("a\nb"))
        assertEquals(listOf("a", "b"), FileCodec.splitLines("a\r\nb"))
        assertEquals(listOf("a", "b"), FileCodec.splitLines("a\rb"))
        assertEquals(listOf("a", "b", ""), FileCodec.splitLines("a\nb\n\n"))
        assertEquals(listOf("\uFEFFa"), FileCodec.splitLines("\uFEFF\uFEFFa\n"))

        // joinLines empty vs non-empty
        assertEquals("", FileCodec.joinLines(emptyList()))
        assertEquals("a\nb\n", FileCodec.joinLines(listOf("a", "b")))
    }

    @Test
    fun canonicalJsonEscapesAllControlCharsAndKeepsSlashesAndRawUtf8() {
        val allControls = buildString {
            for (c in 0x00..0x1F) {
                append(c.toChar())
            }
            append("\"\\/")
            append("سلام 🚀")
        }
        val written = CanonicalJson.writeValue(MetaJsonValue.StringValue(allControls))
        val expected = buildString {
            append('"')
            for (c in 0x00..0x1F) {
                when (c) {
                    0x08 -> append("\\b")
                    0x09 -> append("\\t")
                    0x0A -> append("\\n")
                    0x0C -> append("\\f")
                    0x0D -> append("\\r")
                    else -> append("\\u%04x".format(c))
                }
            }
            append("\\\"\\\\/")
            append("سلام 🚀")
            append('"')
        }
        assertEquals(expected, written)

        // Round-trip through ReminderMeta.decode
        val meta = ReminderMeta(unknownFields = mapOf("k" to MetaJsonValue.StringValue(allControls)))
        val decoded = ReminderMeta.decode(meta.encodedField)
        assertEquals(meta.unknownFields, decoded.unknownFields)
        assertEquals(meta.encodedField, decoded.encodedField)
    }

    @Test
    fun canonicalJsonSortsKeysByUnicodeCodePointNotUtf16CodeUnit() {
        // U+FFFD (0xFFFD) < U+1F680 (🚀, UTF-16 surrogate pair 0xD83D 0xDE80).
        // UTF-16 String.compareTo would sort 🚀 before \uFFFD; Unicode code-point order sorts \uFFFD first.
        val bmpHigh = "\uFFFD"
        val supplementary = "\uD83D\uDE80"
        val obj = mapOf(
            supplementary to MetaJsonValue.IntValue(2),
            bmpHigh to MetaJsonValue.IntValue(1)
        )
        assertEquals("{\"$bmpHigh\":1,\"$supplementary\":2}", CanonicalJson.writeObject(obj))
    }

    @Test
    fun reminderMetaIsEmptyIgnoresCompletedAtAndUnknownFields() {
        val withCompletedAt = ReminderMeta(completedAt = "2026-12-28 14:05")
        assertTrue(withCompletedAt.isEmpty)
        assertEquals("{\"completedAt\":\"2026-12-28 14:05\"}", withCompletedAt.encodedField)

        val withUnknown = ReminderMeta(unknownFields = mapOf("v3Flag" to MetaJsonValue.Bool(true)))
        assertTrue(withUnknown.isEmpty)
        assertEquals("{\"v3Flag\":true}", withUnknown.encodedField)

        val withRepeat = ReminderMeta(repeatRule = RepeatRule(RepeatUnit.DAY, 1))
        assertFalse(withRepeat.isEmpty)
    }

    @Test
    fun repeatRuleEdgesAndDstWinterAnchoredOverlap() {
        // Programmatic constructor clamps & sanitizes
        val clamped = RepeatRule(RepeatUnit.DAY, every = 0, weekend = listOf(5))
        assertEquals(1, clamped.every)
        assertNull(clamped.weekend)

        val weekdaySanitized = RepeatRule(RepeatUnit.WEEKDAY, every = 4, weekend = listOf(6, 5, 5, 99, 0))
        assertEquals(1, weekdaySanitized.every)
        assertEquals(listOf(5, 6), weekdaySanitized.weekend)

        val weekdayDefaultCollapsed = RepeatRule(RepeatUnit.WEEKDAY, weekend = listOf(7, 6))
        assertNull(weekdayDefaultCollapsed.weekend)
        assertEquals(listOf(6, 7), weekdayDefaultCollapsed.effectiveWeekend)

        // WeekendDays.toggling enforces 1..6 invariant
        assertEquals(listOf(5), WeekendDays.toggling(5, listOf(5)))
        assertEquals(listOf(5, 6), WeekendDays.toggling(6, listOf(5)))
        assertEquals(listOf(1, 2, 3, 4, 5, 6), WeekendDays.toggling(7, listOf(1, 2, 3, 4, 5, 6)))

        // DST fall-back overlap when anchored in WINTER (+01:00) advancing into Oct overlap (+02:00/+01:00):
        // FORMAT.md §2.6 & §5.4.3 require resolving to the EARLIER (+02:00) instant (epoch 1792888200).
        val berlin = ZoneId.of("Europe/Berlin")
        val winterDue = ReminderTSVLine.parseDue("2026-01-25 02:30", zone = berlin)!!
        val octNow = ReminderTSVLine.parseDue("2026-10-20 00:00", zone = berlin)!!
        val monthly = RepeatRule(RepeatUnit.MONTH, every = 1)
        val next = monthly.nextDue(after = winterDue, now = octNow, zone = berlin)
        assertEquals("2026-10-25 02:30", ReminderTSVLine.formatDue(next, zone = berlin))
        assertEquals(1792888200L, next.epochSecond)

        // Fallback when `due` is >100,000 days in the past (>273 years)
        val utc = ZoneId.of("UTC")
        val ancientDue = ReminderTSVLine.parseDue("1700-01-01 09:00", zone = utc)!!
        val modernNow = ReminderTSVLine.parseDue("2026-12-25 09:00", zone = utc)!! // Friday
        val nextWeekday = RepeatRule(RepeatUnit.WEEKDAY).nextDue(after = ancientDue, now = modernNow, zone = utc)
        assertEquals("2026-12-28 09:00", ReminderTSVLine.formatDue(nextWeekday, zone = utc))

        val nextDaily = RepeatRule(RepeatUnit.DAY, 1).nextDue(after = ancientDue, now = modernNow, zone = utc)
        assertEquals("2026-12-26 09:00", ReminderTSVLine.formatDue(nextDaily, zone = utc))
    }

    @Test
    fun mutateReminderLineAndIdGeneration() {
        val initial = "a\t2026-12-28 09:00\tAlpha\tNote\t{\"subtasks\":[{\"done\":false,\"id\":\"s1\",\"title\":\"One\"}]}\textra6\n" +
            "b\tsomeday\tBeta\n"

        val mutated = mutateReminderLine(id = "a", inText = initial) { it.togglingSubtask("s1") }
        assertNotNull(mutated)
        assertEquals(
            "a\t2026-12-28 09:00\tAlpha\tNote\t{\"subtasks\":[{\"done\":true,\"id\":\"s1\",\"title\":\"One\"}]}\textra6",
            mutated!!.newLine
        )
        assertTrue(mutated.text.endsWith("b\tsomeday\tBeta\n"))

        assertNull(mutateReminderLine(id = "missing", inText = initial) { it })
        assertNull(mutateReminderLine(id = "a", inText = initial) { it.togglingSubtask("nope") })

        // Generated IDs match Swift's 6-char lowercase alphanumeric rule
        val alphabet = "abcdefghijklmnopqrstuvwxyz0123456789".toSet()
        val seenSubtaskIds = HashSet<String>()
        repeat(100) {
            val id = Subtask.makeID(seenSubtaskIds)
            assertEquals(6, id.length)
            assertTrue(id.all { it in alphabet })
            assertTrue(seenSubtaskIds.add(id))
        }
        val seenReminderIds = HashSet<String>()
        repeat(100) {
            val id = ReminderLine.makeID("Quarterly Review!", seenReminderIds)
            assertTrue(id.startsWith("quarterly-review-"))
            val suffix = id.removePrefix("quarterly-review-")
            assertEquals(6, suffix.length)
            assertTrue(suffix.all { it in alphabet })
            assertTrue(seenReminderIds.add(id))
        }
    }

    @Test
    fun randomizedRoundTripProperties() {
        val rng = Random(20261229)
        val charPool = listOf(
            "a", "Z", "0", " ", "  ", "\t", "\n", "\r\n", "/", "\\", "\"", "'",
            "-", "_", "|", "`", "#", ":", "?", "!", "🎉", "سلام", "تست", "\u00A0", "\u0001", "\b"
        )

        fun randomText(maxParts: Int): String = buildString {
            repeat(rng.nextInt(1, maxParts + 1)) {
                append(charPool[rng.nextInt(charPool.size)])
            }
        }

        // 1. NotesCodec idempotence: encode -> decode -> encode == encode
        // (Avoid generating literal " ;; ", which is a documented v2 non-escaped limitation in FORMAT.md §13.)
        repeat(200) {
            val rawNotes = randomText(20).replace(" ;; ", " ; ; ")
            val encoded1 = NotesCodec.field(rawNotes)
            assertFalse('\t' in encoded1)
            assertFalse('\n' in encoded1)
            assertFalse('\r' in encoded1)
            val decoded = NotesCodec.notes(encoded1)
            val encoded2 = NotesCodec.field(decoded)
            assertEquals(encoded1, encoded2)
        }

        // 2. ReminderMeta encode -> decode -> encode byte-identical round-trip
        val units = RepeatUnit.entries
        repeat(200) {
            val repeatRule = if (rng.nextBoolean()) {
                val unit = units[rng.nextInt(units.size)]
                val every = rng.nextInt(1, 10)
                val weekend = if (unit == RepeatUnit.WEEKDAY && rng.nextBoolean()) {
                    (1..7).shuffled(rng).take(rng.nextInt(1, 7)).sorted()
                } else {
                    null
                }
                RepeatRule(unit = unit, every = every, weekend = weekend)
            } else {
                null
            }
            val subtasks = List(rng.nextInt(0, 4)) { idx ->
                val title = randomText(8).ifEmpty { "task-$idx" }
                Subtask(id = "st$idx", title = title, done = rng.nextBoolean())
            }
            val unknown = if (rng.nextBoolean()) {
                mapOf(
                    "zFlag" to MetaJsonValue.Bool(rng.nextBoolean()),
                    "aNum" to MetaJsonValue.IntValue(rng.nextLong(-1000, 1000)),
                    "mNested" to MetaJsonValue.ObjectValue(
                        mapOf(
                            "b" to MetaJsonValue.StringValue(randomText(6)),
                            "a" to MetaJsonValue.Null
                        )
                    )
                )
            } else {
                emptyMap()
            }
            val completedAt = if (rng.nextBoolean()) "2026-12-28 14:05" else null
            val meta = ReminderMeta(
                repeatRule = repeatRule,
                subtasks = subtasks,
                completedAt = completedAt,
                unknownFields = unknown
            )
            val encoded1 = meta.encodedField
            assertFalse('\t' in encoded1)
            assertFalse('\n' in encoded1)
            assertFalse('\r' in encoded1)
            val decoded = ReminderMeta.decode(encoded1)
            assertEquals(meta, decoded)
            assertEquals(encoded1, decoded.encodedField)
        }

        // 3. ReminderLine.make -> ReminderTSVLine.parse -> text idempotence
        repeat(200) {
            val rawId = "id-${it}-${randomText(4)}"
            val cleanId = ReminderLine.sanitizeField(rawId).ifEmpty { "id-$it" }
            val rawTitle = "Title ${randomText(8)}"
            val rawDue = if (rng.nextBoolean()) "2026-12-29 09:30" else if (rng.nextBoolean()) "" else "next week"
            val rawNotes = randomText(15).replace(" ;; ", " ; ; ")
            val meta = ReminderMeta(
                repeatRule = if (rng.nextBoolean()) RepeatRule(RepeatUnit.WEEK, 2) else null,
                subtasks = if (rng.nextBoolean()) listOf(Subtask("s1", "a / b", true)) else emptyList(),
                completedAt = "2026-12-28 00:00", // must be stripped by ReminderLine.make
                unknownFields = if (rng.nextBoolean()) mapOf("ext" to MetaJsonValue.IntValue(7)) else emptyMap()
            )
            val extra = if (rng.nextBoolean()) listOf("col6", "col7") else emptyList()

            val line = ReminderLine.make(
                id = cleanId,
                dueRaw = rawDue,
                title = rawTitle,
                notes = rawNotes,
                meta = meta,
                extraColumns = extra
            )
            assertFalse('\n' in line)
            assertFalse('\r' in line)

            val parsed = ReminderTSVLine.parse(line)
            assertNotNull(parsed, "Failed to parse generated line: $line")
            assertNull(parsed!!.meta.completedAt)
            assertEquals(line, parsed.text)
            assertEquals(extra, parsed.extraColumns)
            assertEquals(meta.unknownFields, parsed.meta.unknownFields)
        }
    }
}
