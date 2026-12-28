import Foundation

// MARK: - Fixture JSON Models

private struct FixtureRepeatRule: Decodable, Equatable {
    let unit: String
    let every: Int
    let weekend: [Int]?

    func toRepeatRule() throws -> RepeatRule {
        guard let u = RepeatRule.Unit(rawValue: unit) else {
            throw FixtureError("unknown repeat unit '\(unit)'")
        }
        return RepeatRule(unit: u, every: every, weekend: weekend)
    }

    static func from(_ rule: RepeatRule) -> FixtureRepeatRule {
        FixtureRepeatRule(unit: rule.unit.rawValue, every: rule.every, weekend: rule.weekend)
    }
}

private struct FixtureSubtask: Decodable, Equatable {
    let id: String
    let title: String
    let done: Bool

    func toSubtask() -> Subtask {
        Subtask(id: id, title: title, done: done)
    }

    static func from(_ s: Subtask) -> FixtureSubtask {
        FixtureSubtask(id: s.id, title: s.title, done: s.done)
    }
}

private struct FixtureMeta: Decodable, Equatable {
    let `repeat`: FixtureRepeatRule?
    let subtasks: [FixtureSubtask]
    let completedAt: String?
    let unknownFields: [String: MetaJSONValue]?

    func toReminderMeta() throws -> ReminderMeta {
        ReminderMeta(
            repeatRule: try self.repeat?.toRepeatRule(),
            subtasks: subtasks.map { $0.toSubtask() },
            completedAt: completedAt,
            unknownFields: unknownFields ?? [:]
        )
    }

    static func from(_ m: ReminderMeta) -> FixtureMeta {
        FixtureMeta(
            repeat: m.repeatRule.map(FixtureRepeatRule.from),
            subtasks: m.subtasks.map(FixtureSubtask.from),
            completedAt: m.completedAt,
            unknownFields: m.unknownFields.isEmpty ? nil : m.unknownFields
        )
    }
}

private struct FixtureDetailPart: Decodable, Equatable {
    let type: String
    let value: String

    static func from(_ part: DetailPart) -> FixtureDetailPart {
        switch part {
        case .text(let s): return FixtureDetailPart(type: "text", value: s)
        case .code(let c): return FixtureDetailPart(type: "code", value: c)
        }
    }
}

// lines.json
private struct LinesFixtureFile: Decodable {
    struct ParsedExpected: Decodable, Equatable {
        let id: String
        let due: String
        let title: String
        let notesField: String
        let notes: String
        let meta: FixtureMeta
        let extraColumns: [String]?
    }

    struct ParseAndEncodeCase: Decodable {
        let name: String
        let line: String
        let valid: Bool
        let expected: ParsedExpected?
        let expectedReencoded: String?
        let expectedLegacyDetails: [FixtureDetailPart]?
    }

    struct ParseDueCase: Decodable {
        let name: String
        let raw: String
        let timeZone: String
        let valid: Bool
        let expectedFormatted: String?
        let expectedEpoch: Int?
    }

    struct MakeLineCase: Decodable {
        let name: String
        let id: String
        let dueRaw: String
        let title: String
        let notes: String
        let meta: FixtureMeta
        let extraColumns: [String]?
        let expectedLine: String
    }

    struct MakeIDCase: Decodable {
        let name: String
        let title: String
        let existingIDs: [String]
        let suffixes: [String]
        let expectedID: String
    }

    struct ParseRemindersCase: Decodable {
        let name: String
        let text: String
        let expectedIDs: [String]
        let expectedDueRawByID: [String: String]?
        let now: String?
        let expectedDueIDs: [String]?
    }

    let parseAndEncode: [ParseAndEncodeCase]
    let parseDue: [ParseDueCase]?
    let makeLine: [MakeLineCase]
    let makeID: [MakeIDCase]
    let parseReminders: [ParseRemindersCase]
}

// notes.json
private struct NotesFixtureFile: Decodable {
    struct EncodeCase: Decodable {
        let name: String
        let notes: String
        let expectedField: String
    }
    struct DecodeCase: Decodable {
        let name: String
        let field: String
        let expectedNotes: String
    }
    let encode: [EncodeCase]
    let decode: [DecodeCase]
}

// meta.json
private struct MetaFixtureFile: Decodable {
    struct EncodeCase: Decodable {
        let name: String
        let meta: FixtureMeta
        let expectedField: String
    }
    struct DecodeCase: Decodable {
        let name: String
        let field: String
        let expectedMeta: FixtureMeta
        let expectedReencoded: String
    }
    let encode: [EncodeCase]
    let decode: [DecodeCase]
}

// repeat.json
private struct RepeatFixtureFile: Decodable {
    struct NextDueCase: Decodable {
        let name: String
        let due: String
        let rule: FixtureRepeatRule
        let now: String
        let timeZone: String
        let expected: String
        let expectedEpoch: Int?
    }
    struct ShortLabelCase: Decodable {
        let name: String
        let rule: FixtureRepeatRule
        let expected: String
    }
    let nextDue: [NextDueCase]
    let shortLabel: [ShortLabelCase]
}

// completion.json
private struct CompletionFixtureFile: Decodable {
    struct Case: Decodable {
        let name: String
        let line: String
        let now: String
        let expectedActiveLine: String?
        let expectedCompletedLine: String
    }
    let cases: [Case]
}

// subtasks.json
private struct SubtasksFixtureFile: Decodable {
    struct ToggleCase: Decodable {
        let name: String
        let line: String
        let subtaskID: String
        let expectedLine: String?
    }
    struct SetCase: Decodable {
        let name: String
        let line: String
        let subtaskID: String
        let done: Bool
        let expectedLine: String?
    }
    let toggle: [ToggleCase]
    let set: [SetCase]
}

// completed-log.json
private struct CompletedLogFixtureFile: Decodable {
    struct EntriesCase: Decodable {
        let name: String
        let text: String
        let expectedIDs: [String]
        let expectedLines: [String]
    }
    struct AppendCase: Decodable {
        let name: String
        let text: String
        let entryLine: String
        let expectedText: String
    }
    struct RemoveCase: Decodable {
        let name: String
        let text: String
        let exactLine: String
        let expectedText: String
        let expectedRemoved: Bool
    }
    struct RestoreCase: Decodable {
        let name: String
        let entryLine: String
        let existingIDs: [String]
        let expectNewID: Bool
        let expectedLine: String?
        let expectedIDPrefix: String?
        let expectedRest: String?
    }
    struct MergeCase: Decodable {
        let name: String
        let folder: String
        let device: String
        let expectedText: String
    }
    let entries: [EntriesCase]
    let append: [AppendCase]
    let remove: [RemoveCase]
    let restore: [RestoreCase]
    let merge: [MergeCase]
}

// merge.json
private struct MergeFixtureFile: Decodable {
    struct MergeCase: Decodable {
        let name: String
        let folder: String
        let device: String
        let expectedText: String
        let expectedAddedFromDevice: Int
    }
    struct SameCase: Decodable {
        let name: String
        let a: String
        let b: String
        let expected: Bool
    }
    struct RemoveCase: Decodable {
        let name: String
        let text: String
        let id: String
        let expectedText: String?
        let expectedRemovedLine: String?
        let expectedIndex: Int?
    }
    struct ReinsertCase: Decodable {
        let name: String
        let text: String
        let line: String
        let index: Int
        let expectedText: String
    }
    struct AppendCase: Decodable {
        let name: String
        let text: String
        let line: String
        let expectedText: String
    }
    struct ReplaceCase: Decodable {
        let name: String
        let text: String
        let id: String
        let line: String
        let expectedText: String?
    }
    let merge: [MergeCase]
    let sameReminders: [SameCase]
    let remove: [RemoveCase]
    let reinsert: [ReinsertCase]
    let append: [AppendCase]
    let replace: [ReplaceCase]
}

// notified.json
private struct NotifiedFixtureFile: Decodable {
    struct MatchesCase: Decodable {
        let name: String
        let fileText: String
        let id: String
        let due: String
        let expected: Bool
    }
    struct BelongsToCase: Decodable {
        let name: String
        let line: String
        let id: String
        let expected: Bool
    }
    struct AppendCase: Decodable {
        let name: String
        let existingText: String
        let id: String
        let due: String
        let expectedText: String
    }
    struct ClearCase: Decodable {
        let name: String
        let existingText: String
        let id: String
        let expectedText: String
    }
    let matches: [MatchesCase]
    let belongsTo: [BelongsToCase]
    let append: [AppendCase]
    let clear: [ClearCase]
}

// markdown.json
private struct FixtureMDListItem: Decodable, Equatable {
    let text: String
    let isTask: Bool
    let isChecked: Bool
    let children: [FixtureMDBlock]

    static func from(_ item: MDListItem) -> FixtureMDListItem {
        FixtureMDListItem(
            text: item.text,
            isTask: item.isTask,
            isChecked: item.isChecked,
            children: item.children.map(FixtureMDBlock.from)
        )
    }
}

private struct FixtureMDBlock: Decodable, Equatable {
    let type: String
    let level: Int?
    let text: String?
    let lines: [String]?
    let command: String?
    let language: String?
    let code: String?
    let ordered: Bool?
    let start: Int?
    let items: [FixtureMDListItem]?
    let blocks: [FixtureMDBlock]?
    let headers: [String]?
    let alignments: [String]?
    let rows: [[String]]?
    let alt: String?
    let url: String?

    static func from(_ block: MDBlock) -> FixtureMDBlock {
        switch block {
        case .heading(let level, let text):
            return FixtureMDBlock(
                type: "heading", level: level, text: text,
                lines: nil, command: nil, language: nil, code: nil,
                ordered: nil, start: nil, items: nil, blocks: nil,
                headers: nil, alignments: nil, rows: nil, alt: nil, url: nil
            )
        case .paragraph(let lines):
            return FixtureMDBlock(
                type: "paragraph", level: nil, text: nil,
                lines: lines, command: nil, language: nil, code: nil,
                ordered: nil, start: nil, items: nil, blocks: nil,
                headers: nil, alignments: nil, rows: nil, alt: nil, url: nil
            )
        case .command(let cmd):
            return FixtureMDBlock(
                type: "command", level: nil, text: nil,
                lines: nil, command: cmd, language: nil, code: nil,
                ordered: nil, start: nil, items: nil, blocks: nil,
                headers: nil, alignments: nil, rows: nil, alt: nil, url: nil
            )
        case .codeBlock(let language, let code):
            return FixtureMDBlock(
                type: "codeBlock", level: nil, text: nil,
                lines: nil, command: nil, language: language, code: code,
                ordered: nil, start: nil, items: nil, blocks: nil,
                headers: nil, alignments: nil, rows: nil, alt: nil, url: nil
            )
        case .list(let kind, let items):
            let ordered: Bool
            let start: Int?
            switch kind {
            case .unordered:
                ordered = false
                start = nil
            case .ordered(let s):
                ordered = true
                start = s
            }
            return FixtureMDBlock(
                type: "list", level: nil, text: nil,
                lines: nil, command: nil, language: nil, code: nil,
                ordered: ordered, start: start, items: items.map(FixtureMDListItem.from), blocks: nil,
                headers: nil, alignments: nil, rows: nil, alt: nil, url: nil
            )
        case .quote(let inner):
            return FixtureMDBlock(
                type: "quote", level: nil, text: nil,
                lines: nil, command: nil, language: nil, code: nil,
                ordered: nil, start: nil, items: nil, blocks: inner.map(FixtureMDBlock.from),
                headers: nil, alignments: nil, rows: nil, alt: nil, url: nil
            )
        case .rule:
            return FixtureMDBlock(
                type: "rule", level: nil, text: nil,
                lines: nil, command: nil, language: nil, code: nil,
                ordered: nil, start: nil, items: nil, blocks: nil,
                headers: nil, alignments: nil, rows: nil, alt: nil, url: nil
            )
        case .table(let table):
            let alignStrings = table.alignments.map { align -> String in
                switch align {
                case .leading: return "leading"
                case .center: return "center"
                case .trailing: return "trailing"
                }
            }
            return FixtureMDBlock(
                type: "table", level: nil, text: nil,
                lines: nil, command: nil, language: nil, code: nil,
                ordered: nil, start: nil, items: nil, blocks: nil,
                headers: table.headers, alignments: alignStrings, rows: table.rows,
                alt: nil, url: nil
            )
        case .image(let alt, let url):
            return FixtureMDBlock(
                type: "image", level: nil, text: nil,
                lines: nil, command: nil, language: nil, code: nil,
                ordered: nil, start: nil, items: nil, blocks: nil,
                headers: nil, alignments: nil, rows: nil, alt: alt, url: url
            )
        }
    }
}

private struct MarkdownFixtureFile: Decodable {
    struct Case: Decodable {
        let name: String
        let input: String
        let expectedBlocks: [FixtureMDBlock]
        let expectedCodeCommands: [String]
    }
    let cases: [Case]
}

// MARK: - Notified Reference Mirror
// `NotifiedEntries` and `ReminderStore.{parseNotified,appendNotified,clearNotified}`
// currently live in `WorkReminders.swift` (the Mac AppKit app, not compiled into
// `coretests`). Mirroring their exact logic here lets `coretests` validate every
// case in `notified.json` without touching `WorkReminders.swift` or duplicating
// symbols under `ios/WorkReminders/Shared/`.

private enum NotifiedSpecMirror {
    static func key(id: String, dueRaw: String) -> String {
        "\(id)\t\(dueRaw)"
    }

    static func parse(_ text: String) -> Set<String> {
        Set(ReminderParser.splitLines(text).filter { !$0.isEmpty })
    }

    static func matches(id: String, dueRaw: String, in entries: Set<String>) -> Bool {
        entries.contains(key(id: id, dueRaw: dueRaw)) || entries.contains(id)
    }

    static func belongsTo(id: String, line: String) -> Bool {
        if line == id { return true }
        let first = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).first
        return first.map(String.init) == id
    }

    static func append(id: String, dueRaw: String, to existing: String) -> String {
        let prefix = (!existing.isEmpty && !existing.hasSuffix("\n")) ? "\n" : ""
        let entry = key(id: id, dueRaw: dueRaw)
        return existing + "\(prefix)\(entry)\n"
    }

    static func clear(id: String, from content: String) -> String {
        let lines = ReminderParser.splitLines(content)
        let kept = lines.filter { !belongsTo(id: id, line: $0) }
        guard kept.count != lines.count else { return content }
        return kept.isEmpty ? "" : kept.joined(separator: "\n") + "\n"
    }
}

// MARK: - Runner

private struct FixtureError: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}

struct FixtureRunSummary {
    let totalCases: Int
    let failures: Int
    let perFileCounts: [(file: String, cases: Int, failures: Int)]
}

enum FixtureRunner {
    static func runAll() -> FixtureRunSummary {
        let envDir = ProcessInfo.processInfo.environment["WR_FIXTURES"]
        let fixturesPath = (envDir?.isEmpty == false) ? envDir! : "spec/fixtures"
        let fixturesURL = URL(fileURLWithPath: fixturesPath, isDirectory: true)

        let fm = FileManager.default
        let jsonFiles: [String]
        do {
            let entries = try fm.contentsOfDirectory(atPath: fixturesURL.path)
            jsonFiles = entries.filter { $0.hasSuffix(".json") }.sorted()
        } catch {
            print("FAIL fixtures: could not list directory '\(fixturesURL.path)': \(error)")
            return FixtureRunSummary(totalCases: 0, failures: 1, perFileCounts: [])
        }

        if jsonFiles.isEmpty {
            print("FAIL fixtures: no *.json files found in '\(fixturesURL.path)'")
            return FixtureRunSummary(totalCases: 0, failures: 1, perFileCounts: [])
        }

        var totalCases = 0
        var totalFailures = 0
        var perFile: [(file: String, cases: Int, failures: Int)] = []

        for fileName in jsonFiles {
            let fileURL = fixturesURL.appendingPathComponent(fileName)
            var casesInFile = 0
            var failuresInFile = 0
            var seenNames = Set<String>()

            func runCase(_ name: String, _ body: () throws -> Void) {
                casesInFile += 1
                if !seenNames.insert(name).inserted {
                    failuresInFile += 1
                    print("FAIL \(fileName) [\(name)]: duplicate fixture case name")
                    return
                }
                do {
                    try body()
                } catch {
                    failuresInFile += 1
                    print("FAIL \(fileName) [\(name)]: \(error)")
                }
            }

            do {
                let data = try Data(contentsOf: fileURL)
                let decoder = JSONDecoder()

                switch fileName {
                case "lines.json":
                    let suite = try decoder.decode(LinesFixtureFile.self, from: data)
                    runLinesSuite(suite, runCase: runCase)
                case "notes.json":
                    let suite = try decoder.decode(NotesFixtureFile.self, from: data)
                    runNotesSuite(suite, runCase: runCase)
                case "meta.json":
                    let suite = try decoder.decode(MetaFixtureFile.self, from: data)
                    runMetaSuite(suite, runCase: runCase)
                case "repeat.json":
                    let suite = try decoder.decode(RepeatFixtureFile.self, from: data)
                    runRepeatSuite(suite, runCase: runCase)
                case "completion.json":
                    let suite = try decoder.decode(CompletionFixtureFile.self, from: data)
                    runCompletionSuite(suite, runCase: runCase)
                case "subtasks.json":
                    let suite = try decoder.decode(SubtasksFixtureFile.self, from: data)
                    runSubtasksSuite(suite, runCase: runCase)
                case "completed-log.json":
                    let suite = try decoder.decode(CompletedLogFixtureFile.self, from: data)
                    runCompletedLogSuite(suite, runCase: runCase)
                case "merge.json":
                    let suite = try decoder.decode(MergeFixtureFile.self, from: data)
                    runMergeSuite(suite, runCase: runCase)
                case "notified.json":
                    let suite = try decoder.decode(NotifiedFixtureFile.self, from: data)
                    runNotifiedSuite(suite, runCase: runCase)
                case "markdown.json":
                    let suite = try decoder.decode(MarkdownFixtureFile.self, from: data)
                    runMarkdownSuite(suite, runCase: runCase)
                default:
                    failuresInFile += 1
                    print("FAIL \(fileName): unrecognized fixture file")
                }
            } catch {
                failuresInFile += 1
                print("FAIL \(fileName): failed to load/decode: \(error)")
            }

            totalCases += casesInFile
            totalFailures += failuresInFile
            perFile.append((file: fileName, cases: casesInFile, failures: failuresInFile))
            if failuresInFile == 0 {
                print("PASS fixtures/\(fileName) (\(casesInFile) cases)")
            }
        }

        return FixtureRunSummary(
            totalCases: totalCases,
            failures: totalFailures,
            perFileCounts: perFile
        )
    }

    private static func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) throws {
        if actual != expected {
            throw FixtureError("\(label): expected \(expected), got \(actual)")
        }
    }

    // MARK: - Suite Runners

    private static func runLinesSuite(
        _ suite: LinesFixtureFile,
        runCase: (String, () throws -> Void) -> Void
    ) {
        for tc in suite.parseAndEncode {
            runCase(tc.name) {
                let parsed = ReminderTSVLine(line: tc.line)
                if !tc.valid {
                    if parsed != nil {
                        throw FixtureError("expected invalid line to return nil, got \(parsed!)")
                    }
                    return
                }
                guard let tsv = parsed else {
                    throw FixtureError("expected valid ReminderTSVLine, got nil")
                }
                guard let exp = tc.expected else {
                    throw FixtureError("fixture missing 'expected' for valid case")
                }
                let actual = LinesFixtureFile.ParsedExpected(
                    id: tsv.id,
                    due: tsv.due,
                    title: tsv.title,
                    notesField: tsv.notesField,
                    notes: tsv.notes,
                    meta: FixtureMeta.from(tsv.meta),
                    extraColumns: tsv.extraColumns.isEmpty ? nil : tsv.extraColumns
                )
                try checkEqual(actual, exp, "parsed fields")
                if let expReencoded = tc.expectedReencoded {
                    try checkEqual(tsv.text, expReencoded, "re-encoded line")
                }
                if let expLegacy = tc.expectedLegacyDetails {
                    let actualLegacy = ReminderParser.parseDetails(tsv.notesField).map(FixtureDetailPart.from)
                    try checkEqual(actualLegacy, expLegacy, "legacy details")
                }
            }
        }

        for tc in suite.parseDue ?? [] {
            runCase(tc.name) {
                guard let tz = TimeZone(identifier: tc.timeZone) else {
                    throw FixtureError("invalid timeZone '\(tc.timeZone)'")
                }
                let parsed = ReminderTSVLine.parseDue(tc.raw, timeZone: tz)
                if !tc.valid {
                    if let parsed {
                        throw FixtureError("expected parseDue('\(tc.raw)') to return nil, got \(ReminderTSVLine.formatDue(parsed, timeZone: tz))")
                    }
                    return
                }
                guard let date = parsed else {
                    throw FixtureError("expected parseDue('\(tc.raw)') to succeed, got nil")
                }
                if let expFormatted = tc.expectedFormatted {
                    try checkEqual(ReminderTSVLine.formatDue(date, timeZone: tz), expFormatted, "formatted due")
                }
                if let expEpoch = tc.expectedEpoch {
                    try checkEqual(Int(date.timeIntervalSince1970), expEpoch, "epoch seconds")
                }
            }
        }

        for tc in suite.makeLine {
            runCase(tc.name) {
                let meta = try tc.meta.toReminderMeta()
                let actual = ReminderLine.make(
                    id: tc.id,
                    dueRaw: tc.dueRaw,
                    title: tc.title,
                    notes: tc.notes,
                    meta: meta,
                    extraColumns: tc.extraColumns ?? []
                )
                try checkEqual(actual, tc.expectedLine, "ReminderLine.make")
            }
        }

        for tc in suite.makeID {
            runCase(tc.name) {
                var idx = 0
                let actual = ReminderLine.makeID(
                    title: tc.title,
                    existingIDs: Set(tc.existingIDs),
                    randomSuffix: {
                        let s = tc.suffixes[min(idx, tc.suffixes.count - 1)]
                        idx += 1
                        return s
                    }
                )
                try checkEqual(actual, tc.expectedID, "ReminderLine.makeID")
                try checkEqual(idx, tc.suffixes.count, "suffix calls count")
            }
        }

        for tc in suite.parseReminders {
            runCase(tc.name) {
                let reminders = ReminderParser.parseReminders(from: tc.text)
                try checkEqual(reminders.map(\.id), tc.expectedIDs, "sorted IDs")
                if let expectedDueRawByID = tc.expectedDueRawByID {
                    let byID = Dictionary(uniqueKeysWithValues: reminders.map { ($0.id, $0.dueRaw) })
                    for (id, expectedDue) in expectedDueRawByID {
                        try checkEqual(byID[id], expectedDue, "dueRaw for '\(id)'")
                    }
                }
                if let nowStr = tc.now, let expectedDueIDs = tc.expectedDueIDs {
                    guard let nowDate = ReminderTSVLine.parseDue(nowStr) else {
                        throw FixtureError("invalid now '\(nowStr)'")
                    }
                    let actualDueIDs = reminders.filter { $0.isDue(at: nowDate, nowRaw: nowStr) }.map(\.id)
                    try checkEqual(actualDueIDs, expectedDueIDs, "due IDs at \(nowStr)")
                }
            }
        }
    }

    private static func runNotesSuite(
        _ suite: NotesFixtureFile,
        runCase: (String, () throws -> Void) -> Void
    ) {
        for tc in suite.encode {
            runCase(tc.name) {
                let actual = NotesCodec.field(fromNotes: tc.notes)
                try checkEqual(actual, tc.expectedField, "NotesCodec.field")
            }
        }
        for tc in suite.decode {
            runCase(tc.name) {
                let actual = NotesCodec.notes(fromField: tc.field)
                try checkEqual(actual, tc.expectedNotes, "NotesCodec.notes")
            }
        }
    }

    private static func runMetaSuite(
        _ suite: MetaFixtureFile,
        runCase: (String, () throws -> Void) -> Void
    ) {
        for tc in suite.encode {
            runCase(tc.name) {
                let meta = try tc.meta.toReminderMeta()
                let actual = meta.encodedField
                try checkEqual(actual, tc.expectedField, "ReminderMeta.encodedField")
            }
        }
        for tc in suite.decode {
            runCase(tc.name) {
                let decoded = ReminderMeta.decode(tc.field)
                try checkEqual(FixtureMeta.from(decoded), tc.expectedMeta, "ReminderMeta.decode")
                try checkEqual(decoded.encodedField, tc.expectedReencoded, "re-encoded meta")
            }
        }
    }

    private static func runRepeatSuite(
        _ suite: RepeatFixtureFile,
        runCase: (String, () throws -> Void) -> Void
    ) {
        for tc in suite.nextDue {
            runCase(tc.name) {
                guard let tz = TimeZone(identifier: tc.timeZone) else {
                    throw FixtureError("invalid timeZone '\(tc.timeZone)'")
                }
                var cal = Calendar(identifier: .gregorian)
                cal.locale = Locale(identifier: "en_US_POSIX")
                cal.timeZone = tz

                guard let dueDate = ReminderTSVLine.parseDue(tc.due, timeZone: tz) else {
                    throw FixtureError("failed to parse due '\(tc.due)'")
                }
                guard let nowDate = ReminderTSVLine.parseDue(tc.now, timeZone: tz) else {
                    throw FixtureError("failed to parse now '\(tc.now)'")
                }

                let rule = try tc.rule.toRepeatRule()
                let nextDate = rule.nextDue(after: dueDate, now: nowDate, calendar: cal)
                let actual = ReminderTSVLine.formatDue(nextDate, timeZone: tz)
                try checkEqual(actual, tc.expected, "nextDue")
                if let expEpoch = tc.expectedEpoch {
                    try checkEqual(Int(nextDate.timeIntervalSince1970), expEpoch, "nextDue epoch")
                }
            }
        }

        for tc in suite.shortLabel {
            runCase(tc.name) {
                let rule = try tc.rule.toRepeatRule()
                try checkEqual(rule.shortLabel, tc.expected, "shortLabel")
            }
        }
    }

    private static func runCompletionSuite(
        _ suite: CompletionFixtureFile,
        runCase: (String, () throws -> Void) -> Void
    ) {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "en_US_POSIX")
        cal.timeZone = .autoupdatingCurrent

        for tc in suite.cases {
            runCase(tc.name) {
                guard let tsv = ReminderTSVLine(line: tc.line) else {
                    throw FixtureError("failed to parse input TSV line")
                }
                guard let nowDate = ReminderTSVLine.parseDue(tc.now) else {
                    throw FixtureError("failed to parse now '\(tc.now)'")
                }
                let actualActive = tsv.advancedForCompletion(now: nowDate, calendar: cal)?.line.text
                let actualCompleted = CompletedLog.entry(for: tsv, completedAt: nowDate).text

                try checkEqual(actualActive, tc.expectedActiveLine, "active line")
                try checkEqual(actualCompleted, tc.expectedCompletedLine, "completed line")
            }
        }
    }

    private static func runSubtasksSuite(
        _ suite: SubtasksFixtureFile,
        runCase: (String, () throws -> Void) -> Void
    ) {
        for tc in suite.toggle {
            runCase(tc.name) {
                guard let tsv = ReminderTSVLine(line: tc.line) else {
                    throw FixtureError("failed to parse input TSV line")
                }
                let actual = tsv.togglingSubtask(id: tc.subtaskID)?.text
                try checkEqual(actual, tc.expectedLine, "togglingSubtask")
            }
        }
        for tc in suite.set {
            runCase(tc.name) {
                guard let tsv = ReminderTSVLine(line: tc.line) else {
                    throw FixtureError("failed to parse input TSV line")
                }
                let actual = tsv.settingSubtask(id: tc.subtaskID, done: tc.done)?.text
                try checkEqual(actual, tc.expectedLine, "settingSubtask")
            }
        }
    }

    private static func runCompletedLogSuite(
        _ suite: CompletedLogFixtureFile,
        runCase: (String, () throws -> Void) -> Void
    ) {
        for tc in suite.entries {
            runCase(tc.name) {
                let actual = CompletedLog.entries(in: tc.text)
                try checkEqual(actual.map(\.tsv.id), tc.expectedIDs, "entries IDs")
                try checkEqual(actual.map(\.line), tc.expectedLines, "entries lines")
            }
        }
        for tc in suite.append {
            runCase(tc.name) {
                let actual = CompletedLog.appending(tc.entryLine, to: tc.text)
                try checkEqual(actual, tc.expectedText, "CompletedLog.appending")
            }
        }
        for tc in suite.remove {
            runCase(tc.name) {
                let actual = CompletedLog.removing(exactLine: tc.exactLine, from: tc.text)
                try checkEqual(actual.text, tc.expectedText, "removing text")
                try checkEqual(actual.removed, tc.expectedRemoved, "removing flag")
            }
        }
        for tc in suite.restore {
            runCase(tc.name) {
                guard let entryTSV = ReminderTSVLine(line: tc.entryLine) else {
                    throw FixtureError("failed to parse entryLine")
                }
                let existing = Set(tc.existingIDs)
                let actual = CompletedLog.restoredLine(from: entryTSV, existingIDs: existing)
                if !tc.expectNewID {
                    guard let exp = tc.expectedLine else {
                        throw FixtureError("fixture missing expectedLine")
                    }
                    try checkEqual(actual, exp, "restoredLine")
                } else {
                    guard let prefix = tc.expectedIDPrefix, let rest = tc.expectedRest else {
                        throw FixtureError("fixture missing expectedIDPrefix/expectedRest")
                    }
                    guard let tabIdx = actual.firstIndex(of: "\t") else {
                        throw FixtureError("restored line missing tab")
                    }
                    let newID = String(actual[..<tabIdx])
                    let actualRest = String(actual[tabIdx...])
                    if existing.contains(newID) {
                        throw FixtureError("generated id '\(newID)' collides with existingIDs")
                    }
                    if !newID.hasPrefix(prefix) {
                        throw FixtureError("expected id prefix '\(prefix)', got '\(newID)'")
                    }
                    let suffix = String(newID.dropFirst(prefix.count))
                    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789")
                    if suffix.count != 6 || !suffix.allSatisfy({ allowed.contains($0) }) {
                        throw FixtureError("invalid generated suffix '\(suffix)' in '\(newID)'")
                    }
                    try checkEqual(actualRest, rest, "restored remainder after id")
                }
            }
        }
        for tc in suite.merge {
            runCase(tc.name) {
                let actual = CompletedLog.merging(folder: tc.folder, device: tc.device)
                try checkEqual(actual, tc.expectedText, "CompletedLog.merging")
            }
        }
    }

    private static func runMergeSuite(
        _ suite: MergeFixtureFile,
        runCase: (String, () throws -> Void) -> Void
    ) {
        for tc in suite.merge {
            runCase(tc.name) {
                let actual = mergeReminderTexts(folder: tc.folder, device: tc.device)
                try checkEqual(actual.text, tc.expectedText, "merge text")
                try checkEqual(actual.addedFromDevice, tc.expectedAddedFromDevice, "addedFromDevice")
            }
        }
        for tc in suite.sameReminders {
            runCase(tc.name) {
                try checkEqual(sameReminders(tc.a, tc.b), tc.expected, "sameReminders")
            }
        }
        for tc in suite.remove {
            runCase(tc.name) {
                let actual = removeReminder(id: tc.id, from: tc.text)
                try checkEqual(actual?.text, tc.expectedText, "remove text")
                try checkEqual(actual?.removedLine, tc.expectedRemovedLine, "removedLine")
                try checkEqual(actual?.index, tc.expectedIndex, "removed index")
            }
        }
        for tc in suite.reinsert {
            runCase(tc.name) {
                let actual = reinsert(line: tc.line, at: tc.index, into: tc.text)
                try checkEqual(actual, tc.expectedText, "reinsert")
            }
        }
        for tc in suite.append {
            runCase(tc.name) {
                let actual = appendReminder(line: tc.line, to: tc.text)
                try checkEqual(actual, tc.expectedText, "appendReminder")
            }
        }
        for tc in suite.replace {
            runCase(tc.name) {
                let actual = replaceReminder(id: tc.id, with: tc.line, in: tc.text)
                try checkEqual(actual, tc.expectedText, "replaceReminder")
            }
        }
    }

    private static func runNotifiedSuite(
        _ suite: NotifiedFixtureFile,
        runCase: (String, () throws -> Void) -> Void
    ) {
        for tc in suite.matches {
            runCase(tc.name) {
                let entries = NotifiedSpecMirror.parse(tc.fileText)
                let actual = NotifiedSpecMirror.matches(id: tc.id, dueRaw: tc.due, in: entries)
                try checkEqual(actual, tc.expected, "notified matches")
            }
        }
        for tc in suite.belongsTo {
            runCase(tc.name) {
                let actual = NotifiedSpecMirror.belongsTo(id: tc.id, line: tc.line)
                try checkEqual(actual, tc.expected, "notified belongsTo")
            }
        }
        for tc in suite.append {
            runCase(tc.name) {
                let actual = NotifiedSpecMirror.append(id: tc.id, dueRaw: tc.due, to: tc.existingText)
                try checkEqual(actual, tc.expectedText, "notified append")
            }
        }
        for tc in suite.clear {
            runCase(tc.name) {
                let actual = NotifiedSpecMirror.clear(id: tc.id, from: tc.existingText)
                try checkEqual(actual, tc.expectedText, "notified clear")
            }
        }
    }

    private static func runMarkdownSuite(
        _ suite: MarkdownFixtureFile,
        runCase: (String, () throws -> Void) -> Void
    ) {
        for tc in suite.cases {
            runCase(tc.name) {
                let blocks = MDParser.parse(tc.input)
                let actualBlocks = blocks.map(FixtureMDBlock.from)
                try checkEqual(actualBlocks, tc.expectedBlocks, "MDParser.parse")
                let actualCommands = MDParser.codeCommands(in: blocks)
                try checkEqual(actualCommands, tc.expectedCodeCommands, "MDParser.codeCommands")
            }
        }
    }
}
