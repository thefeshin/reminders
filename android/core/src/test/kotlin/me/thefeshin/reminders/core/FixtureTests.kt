package me.thefeshin.reminders.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import org.junit.jupiter.api.Assertions.fail
import org.junit.jupiter.api.Test
import java.nio.file.Files
import java.nio.file.Path
import java.time.ZoneId
import kotlin.io.path.extension
import kotlin.io.path.isDirectory
import kotlin.io.path.isRegularFile
import kotlin.io.path.name

/**
 * Runs every golden fixture JSON file in `spec/fixtures/` except `notified.json`
 * (Mac-only state per `docs/FORMAT.md` §10).
 *
 * Fixture directory resolution order:
 * 1. System property `WR_FIXTURES` (also populated from Gradle `-PwrFixtures=...`)
 * 2. System property `wr.fixtures`
 * 3. Environment variable `WR_FIXTURES`
 * 4. System property `wr.fixtures.default` (`../spec/fixtures` relative to `android/`)
 * 5. Fallback relative path `../spec/fixtures`
 */
class FixtureTests {

    private val json = Json {
        ignoreUnknownKeys = true
    }

    private class FixtureFailure(message: String) : RuntimeException(message)

    // MARK: - Fixture Models

    @Serializable
    private data class FixtureRepeatRule(
        val unit: String,
        val every: Int,
        val weekend: List<Int>? = null
    ) {
        fun toRepeatRule(): RepeatRule {
            val u = RepeatUnit.fromWireValue(unit)
                ?: throw FixtureFailure("unknown repeat unit '$unit'")
            return RepeatRule(unit = u, every = every, weekend = weekend)
        }

        companion object {
            fun from(rule: RepeatRule): FixtureRepeatRule =
                FixtureRepeatRule(unit = rule.unit.wireValue, every = rule.every, weekend = rule.weekend)
        }
    }

    @Serializable
    private data class FixtureSubtask(
        val id: String,
        val title: String,
        val done: Boolean
    ) {
        fun toSubtask(): Subtask = Subtask(id = id, title = title, done = done)

        companion object {
            fun from(s: Subtask): FixtureSubtask = FixtureSubtask(id = s.id, title = s.title, done = s.done)
        }
    }

    @Serializable
    private data class FixtureMeta(
        val repeat: FixtureRepeatRule? = null,
        val subtasks: List<FixtureSubtask> = emptyList(),
        val completedAt: String? = null,
        val unknownFields: Map<String, JsonElement>? = null
    ) {
        fun toReminderMeta(): ReminderMeta = ReminderMeta(
            repeatRule = repeat?.toRepeatRule(),
            subtasks = subtasks.map { it.toSubtask() },
            completedAt = completedAt,
            unknownFields = unknownFields?.mapValues { (_, v) -> MetaJsonValue.fromJsonElement(v) }
                ?: emptyMap()
        )
    }

    private data class NormalizedMeta(
        val repeatRule: RepeatRule?,
        val subtasks: List<Subtask>,
        val completedAt: String?,
        val unknownFields: Map<String, MetaJsonValue>
    ) {
        companion object {
            fun from(m: ReminderMeta): NormalizedMeta = NormalizedMeta(
                repeatRule = m.repeatRule,
                subtasks = m.subtasks,
                completedAt = m.normalizedCompletedAt,
                unknownFields = m.unknownFields
            )
        }
    }

    // lines.json
    @Serializable
    private data class LinesFixtureFile(
        val parseAndEncode: List<ParseAndEncodeCase>,
        val parseDue: List<ParseDueCase> = emptyList(),
        val makeLine: List<MakeLineCase>,
        val makeID: List<MakeIDCase>,
        val parseReminders: List<ParseRemindersCase>
    ) {
        @Serializable
        data class ParsedExpected(
            val id: String,
            val due: String,
            val title: String,
            val notesField: String,
            val notes: String,
            val meta: FixtureMeta,
            val extraColumns: List<String>? = null
        )

        @Serializable
        data class ParseAndEncodeCase(
            val name: String,
            val line: String,
            val valid: Boolean,
            val expected: ParsedExpected? = null,
            val expectedReencoded: String? = null
        )

        @Serializable
        data class ParseDueCase(
            val name: String,
            val raw: String,
            val timeZone: String,
            val valid: Boolean,
            val expectedFormatted: String? = null,
            val expectedEpoch: Long? = null
        )

        @Serializable
        data class MakeLineCase(
            val name: String,
            val id: String,
            val dueRaw: String,
            val title: String,
            val notes: String,
            val meta: FixtureMeta,
            val extraColumns: List<String>? = null,
            val expectedLine: String
        )

        @Serializable
        data class MakeIDCase(
            val name: String,
            val title: String,
            val existingIDs: List<String>,
            val suffixes: List<String>,
            val expectedID: String
        )

        @Serializable
        data class ParseRemindersCase(
            val name: String,
            val text: String,
            val expectedIDs: List<String>,
            val expectedDueRawByID: Map<String, String>? = null,
            val now: String? = null,
            val expectedDueIDs: List<String>? = null
        )
    }

    // notes.json
    @Serializable
    private data class NotesFixtureFile(
        val encode: List<EncodeCase>,
        val decode: List<DecodeCase>
    ) {
        @Serializable
        data class EncodeCase(val name: String, val notes: String, val expectedField: String)

        @Serializable
        data class DecodeCase(val name: String, val field: String, val expectedNotes: String)
    }

    // meta.json
    @Serializable
    private data class MetaFixtureFile(
        val encode: List<EncodeCase>,
        val decode: List<DecodeCase>
    ) {
        @Serializable
        data class EncodeCase(val name: String, val meta: FixtureMeta, val expectedField: String)

        @Serializable
        data class DecodeCase(
            val name: String,
            val field: String,
            val expectedMeta: FixtureMeta,
            val expectedReencoded: String
        )
    }

    // repeat.json
    @Serializable
    private data class RepeatFixtureFile(
        val nextDue: List<NextDueCase>,
        val shortLabel: List<ShortLabelCase>
    ) {
        @Serializable
        data class NextDueCase(
            val name: String,
            val due: String,
            val rule: FixtureRepeatRule,
            val now: String,
            val timeZone: String,
            val expected: String,
            val expectedEpoch: Long? = null
        )

        @Serializable
        data class ShortLabelCase(
            val name: String,
            val rule: FixtureRepeatRule,
            val expected: String
        )
    }

    // completion.json
    @Serializable
    private data class CompletionFixtureFile(
        val cases: List<Case>
    ) {
        @Serializable
        data class Case(
            val name: String,
            val line: String,
            val now: String,
            val expectedActiveLine: String? = null,
            val expectedCompletedLine: String
        )
    }

    // subtasks.json
    @Serializable
    private data class SubtasksFixtureFile(
        val toggle: List<ToggleCase>,
        val set: List<SetCase>
    ) {
        @Serializable
        data class ToggleCase(
            val name: String,
            val line: String,
            val subtaskID: String,
            val expectedLine: String? = null
        )

        @Serializable
        data class SetCase(
            val name: String,
            val line: String,
            val subtaskID: String,
            val done: Boolean,
            val expectedLine: String? = null
        )
    }

    // completed-log.json
    @Serializable
    private data class CompletedLogFixtureFile(
        val entries: List<EntriesCase>,
        val append: List<AppendCase>,
        val remove: List<RemoveCase>,
        val restore: List<RestoreCase>,
        val merge: List<MergeCase>
    ) {
        @Serializable
        data class EntriesCase(
            val name: String,
            val text: String,
            val expectedIDs: List<String>,
            val expectedLines: List<String>
        )

        @Serializable
        data class AppendCase(
            val name: String,
            val text: String,
            val entryLine: String,
            val expectedText: String
        )

        @Serializable
        data class RemoveCase(
            val name: String,
            val text: String,
            val exactLine: String,
            val expectedText: String,
            val expectedRemoved: Boolean
        )

        @Serializable
        data class RestoreCase(
            val name: String,
            val entryLine: String,
            val existingIDs: List<String>,
            val expectNewID: Boolean,
            val expectedLine: String? = null,
            val expectedIDPrefix: String? = null,
            val expectedRest: String? = null
        )

        @Serializable
        data class MergeCase(
            val name: String,
            val folder: String,
            val device: String,
            val expectedText: String
        )
    }

    // merge.json
    @Serializable
    private data class MergeFixtureFile(
        val merge: List<MergeCase>,
        val sameReminders: List<SameCase>,
        val remove: List<RemoveCase>,
        val reinsert: List<ReinsertCase>,
        val append: List<AppendCase>,
        val replace: List<ReplaceCase>
    ) {
        @Serializable
        data class MergeCase(
            val name: String,
            val folder: String,
            val device: String,
            val expectedText: String,
            val expectedAddedFromDevice: Int
        )

        @Serializable
        data class SameCase(
            val name: String,
            val a: String,
            val b: String,
            val expected: Boolean
        )

        @Serializable
        data class RemoveCase(
            val name: String,
            val text: String,
            val id: String,
            val expectedText: String? = null,
            val expectedRemovedLine: String? = null,
            val expectedIndex: Int? = null
        )

        @Serializable
        data class ReinsertCase(
            val name: String,
            val text: String,
            val line: String,
            val index: Int,
            val expectedText: String
        )

        @Serializable
        data class AppendCase(
            val name: String,
            val text: String,
            val line: String,
            val expectedText: String
        )

        @Serializable
        data class ReplaceCase(
            val name: String,
            val text: String,
            val id: String,
            val line: String,
            val expectedText: String? = null
        )
    }

    // markdown.json
    @Serializable
    private data class FixtureMDListItem(
        val text: String,
        val isTask: Boolean,
        val isChecked: Boolean,
        val children: List<FixtureMDBlock>
    ) {
        companion object {
            fun from(item: MDListItem): FixtureMDListItem = FixtureMDListItem(
                text = item.text,
                isTask = item.isTask,
                isChecked = item.isChecked,
                children = item.children.map(FixtureMDBlock::from)
            )
        }
    }

    @Serializable
    private data class FixtureMDBlock(
        val type: String,
        val level: Int? = null,
        val text: String? = null,
        val lines: List<String>? = null,
        val command: String? = null,
        val language: String? = null,
        val code: String? = null,
        val ordered: Boolean? = null,
        val start: Int? = null,
        val items: List<FixtureMDListItem>? = null,
        val blocks: List<FixtureMDBlock>? = null,
        val headers: List<String>? = null,
        val alignments: List<String>? = null,
        val rows: List<List<String>>? = null,
        val alt: String? = null,
        val url: String? = null
    ) {
        companion object {
            fun from(block: MDBlock): FixtureMDBlock = when (block) {
                is MDBlock.Heading -> FixtureMDBlock(type = "heading", level = block.level, text = block.text)
                is MDBlock.Paragraph -> FixtureMDBlock(type = "paragraph", lines = block.lines)
                is MDBlock.Command -> FixtureMDBlock(type = "command", command = block.command)
                is MDBlock.CodeBlock -> FixtureMDBlock(type = "codeBlock", language = block.language, code = block.code)
                is MDBlock.ListBlock -> when (val k = block.kind) {
                    MDListKind.Unordered -> FixtureMDBlock(
                        type = "list",
                        ordered = false,
                        start = null,
                        items = block.items.map(FixtureMDListItem::from)
                    )
                    is MDListKind.Ordered -> FixtureMDBlock(
                        type = "list",
                        ordered = true,
                        start = k.start,
                        items = block.items.map(FixtureMDListItem::from)
                    )
                }
                is MDBlock.Quote -> FixtureMDBlock(
                    type = "quote",
                    blocks = block.blocks.map(::from)
                )
                MDBlock.Rule -> FixtureMDBlock(type = "rule")
                is MDBlock.Table -> FixtureMDBlock(
                    type = "table",
                    headers = block.table.headers,
                    alignments = block.table.alignments.map { it.wireValue },
                    rows = block.table.rows
                )
                is MDBlock.Image -> FixtureMDBlock(type = "image", alt = block.alt, url = block.url)
            }
        }
    }

    @Serializable
    private data class MarkdownFixtureFile(
        val cases: List<Case>
    ) {
        @Serializable
        data class Case(
            val name: String,
            val input: String,
            val expectedBlocks: List<FixtureMDBlock>,
            val expectedCodeCommands: List<String>
        )
    }

    // MARK: - Runner

    private fun resolveFixturesDir(): Path {
        val explicit = System.getProperty("WR_FIXTURES")
            ?: System.getProperty("wr.fixtures")
            ?: System.getenv("WR_FIXTURES")?.takeIf { it.isNotEmpty() }
            ?: System.getProperty("wr.fixtures.default")
            ?: "../spec/fixtures"
        return Path.of(explicit)
    }

    @Test
    fun runAllGoldenFixtures() {
        val fixturesDir = resolveFixturesDir()
        if (!Files.exists(fixturesDir) || !fixturesDir.isDirectory()) {
            fail<Unit>("Fixtures directory does not exist or is not a directory: '$fixturesDir'")
        }

        val jsonFiles = Files.list(fixturesDir).use { stream ->
            stream.filter { it.isRegularFile() && it.extension == "json" }
                .sorted(Comparator.comparing { it.name })
                .toList()
        }

        if (jsonFiles.isEmpty()) {
            fail<Unit>("No *.json fixture files found in '$fixturesDir'")
        }

        val failures = mutableListOf<String>()
        var totalCases = 0
        var filesRun = 0

        for (file in jsonFiles) {
            val fileName = file.name
            if (fileName == "notified.json") {
                println("SKIP fixtures/$fileName (Mac-only state per FORMAT.md §10)")
                continue
            }

            filesRun++
            var casesInFile = 0
            var failuresInFile = 0
            val seenNames = HashSet<String>()

            fun runCase(caseName: String, body: () -> Unit) {
                casesInFile++
                if (!seenNames.add(caseName)) {
                    failuresInFile++
                    val msg = "$fileName [$caseName]: duplicate fixture case name"
                    failures.add(msg)
                    println("FAIL $msg")
                    return
                }
                try {
                    body()
                } catch (e: Throwable) {
                    failuresInFile++
                    val msg = "$fileName [$caseName]: ${e.message ?: e::class.simpleName}"
                    failures.add(msg)
                    println("FAIL $msg")
                }
            }

            try {
                val raw = FileCodec.decodeUtf8Strict(Files.readAllBytes(file))
                when (fileName) {
                    "lines.json" -> runLinesSuite(json.decodeFromString(raw), ::runCase)
                    "notes.json" -> runNotesSuite(json.decodeFromString(raw), ::runCase)
                    "meta.json" -> runMetaSuite(json.decodeFromString(raw), ::runCase)
                    "repeat.json" -> runRepeatSuite(json.decodeFromString(raw), ::runCase)
                    "completion.json" -> runCompletionSuite(json.decodeFromString(raw), ::runCase)
                    "subtasks.json" -> runSubtasksSuite(json.decodeFromString(raw), ::runCase)
                    "completed-log.json" -> runCompletedLogSuite(json.decodeFromString(raw), ::runCase)
                    "merge.json" -> runMergeSuite(json.decodeFromString(raw), ::runCase)
                    "markdown.json" -> runMarkdownSuite(json.decodeFromString(raw), ::runCase)
                    else -> {
                        failuresInFile++
                        val msg = "$fileName: unrecognized fixture file"
                        failures.add(msg)
                        println("FAIL $msg")
                    }
                }
            } catch (e: Throwable) {
                failuresInFile++
                val msg = "$fileName: failed to load/decode: ${e.message ?: e::class.simpleName}"
                failures.add(msg)
                println("FAIL $msg")
            }

            totalCases += casesInFile
            if (failuresInFile == 0) {
                println("PASS fixtures/$fileName ($casesInFile cases)")
            } else {
                println("FAIL fixtures/$fileName ($casesInFile cases, $failuresInFile failed)")
            }
        }

        if (filesRun == 0 || totalCases == 0) {
            fail<Unit>("No fixture cases executed from '$fixturesDir'")
        }

        println("TOTAL fixtures: $totalCases cases across $filesRun files (${failures.size} failures)")

        if (failures.isNotEmpty()) {
            fail<Unit>(
                "Fixture failures (${failures.size}/$totalCases):\n" +
                    failures.joinToString("\n")
            )
        }
    }

    private fun <T> checkEqual(actual: T, expected: T, label: String) {
        if (actual != expected) {
            throw FixtureFailure("$label:\n  expected: $expected\n  actual:   $actual")
        }
    }

    // MARK: - Suite Runners

    private fun runLinesSuite(
        suite: LinesFixtureFile,
        runCase: (String, () -> Unit) -> Unit
    ) {
        for (tc in suite.parseAndEncode) {
            runCase(tc.name) {
                val parsed = ReminderTSVLine.parse(tc.line)
                if (!tc.valid) {
                    if (parsed != null) {
                        throw FixtureFailure("expected invalid line to return null, got $parsed")
                    }
                    return@runCase
                }
                val tsv = parsed ?: throw FixtureFailure("expected valid ReminderTSVLine, got null")
                val exp = tc.expected ?: throw FixtureFailure("fixture missing 'expected' for valid case")

                checkEqual(tsv.id, exp.id, "id")
                checkEqual(tsv.due, exp.due, "due")
                checkEqual(tsv.title, exp.title, "title")
                checkEqual(tsv.notesField, exp.notesField, "notesField")
                checkEqual(tsv.notes, exp.notes, "notes")
                checkEqual(
                    NormalizedMeta.from(tsv.meta),
                    NormalizedMeta.from(exp.meta.toReminderMeta()),
                    "meta"
                )
                checkEqual(tsv.extraColumns, exp.extraColumns ?: emptyList(), "extraColumns")
                if (tc.expectedReencoded != null) {
                    checkEqual(tsv.text, tc.expectedReencoded, "re-encoded line")
                }
            }
        }

        for (tc in suite.parseDue) {
            runCase(tc.name) {
                val zone = ZoneId.of(tc.timeZone)
                val parsed = ReminderTSVLine.parseDue(tc.raw, zone = zone)
                if (!tc.valid) {
                    if (parsed != null) {
                        throw FixtureFailure(
                            "expected parseDue('${tc.raw}') to return null, got ${ReminderTSVLine.formatDue(parsed, zone)}"
                        )
                    }
                    return@runCase
                }
                val instant = parsed ?: throw FixtureFailure("expected parseDue('${tc.raw}') to succeed, got null")
                if (tc.expectedFormatted != null) {
                    checkEqual(ReminderTSVLine.formatDue(instant, zone = zone), tc.expectedFormatted, "formatted due")
                }
                if (tc.expectedEpoch != null) {
                    checkEqual(instant.epochSecond, tc.expectedEpoch, "epoch seconds")
                }
            }
        }

        for (tc in suite.makeLine) {
            runCase(tc.name) {
                val actual = ReminderLine.make(
                    id = tc.id,
                    dueRaw = tc.dueRaw,
                    title = tc.title,
                    notes = tc.notes,
                    meta = tc.meta.toReminderMeta(),
                    extraColumns = tc.extraColumns ?: emptyList()
                )
                checkEqual(actual, tc.expectedLine, "ReminderLine.make")
            }
        }

        for (tc in suite.makeID) {
            runCase(tc.name) {
                var idx = 0
                val actual = ReminderLine.makeID(
                    title = tc.title,
                    existingIDs = tc.existingIDs.toSet(),
                    randomSuffix = {
                        val s = tc.suffixes[minOf(idx, tc.suffixes.lastIndex)]
                        idx++
                        s
                    }
                )
                checkEqual(actual, tc.expectedID, "ReminderLine.makeID")
                checkEqual(idx, tc.suffixes.size, "suffix calls count")
            }
        }

        for (tc in suite.parseReminders) {
            runCase(tc.name) {
                val zone = ZoneId.systemDefault()
                val reminders = ReminderParser.parseReminders(from = tc.text, zone = zone)
                checkEqual(reminders.map { it.id }, tc.expectedIDs, "sorted IDs")
                if (tc.expectedDueRawByID != null) {
                    val byID = reminders.associate { it.id to it.dueRaw }
                    for ((id, expectedDue) in tc.expectedDueRawByID) {
                        checkEqual(byID[id], expectedDue, "dueRaw for '$id'")
                    }
                }
                if (tc.now != null && tc.expectedDueIDs != null) {
                    val nowInstant = ReminderTSVLine.parseDue(tc.now, zone = zone)
                        ?: throw FixtureFailure("invalid now '${tc.now}'")
                    val actualDueIDs = reminders.filter { it.isDue(nowInstant) }.map { it.id }
                    checkEqual(actualDueIDs, tc.expectedDueIDs, "due IDs at ${tc.now}")
                }
            }
        }
    }

    private fun runNotesSuite(
        suite: NotesFixtureFile,
        runCase: (String, () -> Unit) -> Unit
    ) {
        for (tc in suite.encode) {
            runCase(tc.name) {
                checkEqual(NotesCodec.field(tc.notes), tc.expectedField, "NotesCodec.field")
            }
        }
        for (tc in suite.decode) {
            runCase(tc.name) {
                checkEqual(NotesCodec.notes(tc.field), tc.expectedNotes, "NotesCodec.notes")
            }
        }
    }

    private fun runMetaSuite(
        suite: MetaFixtureFile,
        runCase: (String, () -> Unit) -> Unit
    ) {
        for (tc in suite.encode) {
            runCase(tc.name) {
                val meta = tc.meta.toReminderMeta()
                checkEqual(meta.encodedField, tc.expectedField, "ReminderMeta.encodedField")
            }
        }
        for (tc in suite.decode) {
            runCase(tc.name) {
                val decoded = ReminderMeta.decode(tc.field)
                checkEqual(
                    NormalizedMeta.from(decoded),
                    NormalizedMeta.from(tc.expectedMeta.toReminderMeta()),
                    "ReminderMeta.decode"
                )
                checkEqual(decoded.encodedField, tc.expectedReencoded, "re-encoded meta")
            }
        }
    }

    private fun runRepeatSuite(
        suite: RepeatFixtureFile,
        runCase: (String, () -> Unit) -> Unit
    ) {
        for (tc in suite.nextDue) {
            runCase(tc.name) {
                val zone = ZoneId.of(tc.timeZone)
                val dueInstant = ReminderTSVLine.parseDue(tc.due, zone = zone)
                    ?: throw FixtureFailure("failed to parse due '${tc.due}'")
                val nowInstant = ReminderTSVLine.parseDue(tc.now, zone = zone)
                    ?: throw FixtureFailure("failed to parse now '${tc.now}'")
                val rule = tc.rule.toRepeatRule()
                val nextInstant = rule.nextDue(after = dueInstant, now = nowInstant, zone = zone)
                checkEqual(ReminderTSVLine.formatDue(nextInstant, zone = zone), tc.expected, "nextDue")
                if (tc.expectedEpoch != null) {
                    checkEqual(nextInstant.epochSecond, tc.expectedEpoch, "nextDue epoch")
                }
            }
        }

        for (tc in suite.shortLabel) {
            runCase(tc.name) {
                val rule = tc.rule.toRepeatRule()
                checkEqual(rule.shortLabel, tc.expected, "shortLabel")
            }
        }
    }

    private fun runCompletionSuite(
        suite: CompletionFixtureFile,
        runCase: (String, () -> Unit) -> Unit
    ) {
        val zone = ZoneId.systemDefault()
        for (tc in suite.cases) {
            runCase(tc.name) {
                val tsv = ReminderTSVLine.parse(tc.line)
                    ?: throw FixtureFailure("failed to parse input TSV line")
                val nowInstant = ReminderTSVLine.parseDue(tc.now, zone = zone)
                    ?: throw FixtureFailure("failed to parse now '${tc.now}'")
                val actualActive = tsv.advancedForCompletion(now = nowInstant, zone = zone)?.line?.text
                val actualCompleted = CompletedLog.entry(forLine = tsv, completedAt = nowInstant, zone = zone).text
                checkEqual(actualActive, tc.expectedActiveLine, "active line")
                checkEqual(actualCompleted, tc.expectedCompletedLine, "completed line")
            }
        }
    }

    private fun runSubtasksSuite(
        suite: SubtasksFixtureFile,
        runCase: (String, () -> Unit) -> Unit
    ) {
        for (tc in suite.toggle) {
            runCase(tc.name) {
                val tsv = ReminderTSVLine.parse(tc.line)
                    ?: throw FixtureFailure("failed to parse input TSV line")
                checkEqual(tsv.togglingSubtask(tc.subtaskID)?.text, tc.expectedLine, "togglingSubtask")
            }
        }
        for (tc in suite.set) {
            runCase(tc.name) {
                val tsv = ReminderTSVLine.parse(tc.line)
                    ?: throw FixtureFailure("failed to parse input TSV line")
                checkEqual(tsv.settingSubtask(tc.subtaskID, tc.done)?.text, tc.expectedLine, "settingSubtask")
            }
        }
    }

    private fun runCompletedLogSuite(
        suite: CompletedLogFixtureFile,
        runCase: (String, () -> Unit) -> Unit
    ) {
        for (tc in suite.entries) {
            runCase(tc.name) {
                val actual = CompletedLog.entries(tc.text)
                checkEqual(actual.map { it.tsv.id }, tc.expectedIDs, "entries IDs")
                checkEqual(actual.map { it.line }, tc.expectedLines, "entries lines")
            }
        }
        for (tc in suite.append) {
            runCase(tc.name) {
                checkEqual(CompletedLog.appending(tc.entryLine, tc.text), tc.expectedText, "CompletedLog.appending")
            }
        }
        for (tc in suite.remove) {
            runCase(tc.name) {
                val actual = CompletedLog.removing(tc.exactLine, tc.text)
                checkEqual(actual.text, tc.expectedText, "removing text")
                checkEqual(actual.removed, tc.expectedRemoved, "removing flag")
            }
        }
        for (tc in suite.restore) {
            runCase(tc.name) {
                val entryTSV = ReminderTSVLine.parse(tc.entryLine)
                    ?: throw FixtureFailure("failed to parse entryLine")
                val existing = tc.existingIDs.toSet()
                val actual = CompletedLog.restoredLine(from = entryTSV, existingIDs = existing)
                if (!tc.expectNewID) {
                    val exp = tc.expectedLine ?: throw FixtureFailure("fixture missing expectedLine")
                    checkEqual(actual, exp, "restoredLine")
                } else {
                    val prefix = tc.expectedIDPrefix ?: throw FixtureFailure("fixture missing expectedIDPrefix")
                    val rest = tc.expectedRest ?: throw FixtureFailure("fixture missing expectedRest")
                    val tabIdx = actual.indexOf('\t')
                    if (tabIdx < 0) throw FixtureFailure("restored line missing tab")
                    val newID = actual.substring(0, tabIdx)
                    val actualRest = actual.substring(tabIdx)
                    if (newID in existing) {
                        throw FixtureFailure("generated id '$newID' collides with existingIDs")
                    }
                    if (!newID.startsWith(prefix)) {
                        throw FixtureFailure("expected id prefix '$prefix', got '$newID'")
                    }
                    val suffix = newID.removePrefix(prefix)
                    val allowed = "abcdefghijklmnopqrstuvwxyz0123456789".toSet()
                    if (suffix.length != 6 || !suffix.all { it in allowed }) {
                        throw FixtureFailure("invalid generated suffix '$suffix' in '$newID'")
                    }
                    checkEqual(actualRest, rest, "restored remainder after id")
                }
            }
        }
        for (tc in suite.merge) {
            runCase(tc.name) {
                checkEqual(CompletedLog.merging(tc.folder, tc.device), tc.expectedText, "CompletedLog.merging")
            }
        }
    }

    private fun runMergeSuite(
        suite: MergeFixtureFile,
        runCase: (String, () -> Unit) -> Unit
    ) {
        for (tc in suite.merge) {
            runCase(tc.name) {
                val actual = mergeReminderTexts(folder = tc.folder, device = tc.device)
                checkEqual(actual.text, tc.expectedText, "merge text")
                checkEqual(actual.addedFromDevice, tc.expectedAddedFromDevice, "addedFromDevice")
            }
        }
        for (tc in suite.sameReminders) {
            runCase(tc.name) {
                checkEqual(sameReminders(tc.a, tc.b), tc.expected, "sameReminders")
            }
        }
        for (tc in suite.remove) {
            runCase(tc.name) {
                val actual = removeReminder(id = tc.id, from = tc.text)
                checkEqual(actual?.text, tc.expectedText, "remove text")
                checkEqual(actual?.removedLine, tc.expectedRemovedLine, "removedLine")
                checkEqual(actual?.index, tc.expectedIndex, "removed index")
            }
        }
        for (tc in suite.reinsert) {
            runCase(tc.name) {
                checkEqual(reinsert(tc.line, tc.index, tc.text), tc.expectedText, "reinsert")
            }
        }
        for (tc in suite.append) {
            runCase(tc.name) {
                checkEqual(appendReminder(tc.line, tc.text), tc.expectedText, "appendReminder")
            }
        }
        for (tc in suite.replace) {
            runCase(tc.name) {
                checkEqual(replaceReminder(tc.id, tc.line, tc.text), tc.expectedText, "replaceReminder")
            }
        }
    }

    private fun runMarkdownSuite(
        suite: MarkdownFixtureFile,
        runCase: (String, () -> Unit) -> Unit
    ) {
        for (tc in suite.cases) {
            runCase(tc.name) {
                val blocks = MDParser.parse(tc.input)
                val actualBlocks = blocks.map(FixtureMDBlock::from)
                checkEqual(actualBlocks, tc.expectedBlocks, "MDParser.parse")
                val actualCommands = MDParser.codeCommands(blocks)
                checkEqual(actualCommands, tc.expectedCodeCommands, "MDParser.codeCommands")
            }
        }
    }
}
