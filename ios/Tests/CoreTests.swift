import Foundation

private struct TestFailure: Error {
    let message: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        throw TestFailure(message: message)
    }
}

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String = "") throws {
    if actual != expected {
        let prefix = label.isEmpty ? "" : "\(label): "
        throw TestFailure(message: "\(prefix)expected \(expected), got \(actual)")
    }
}

private func makeDate(_ raw: String) throws -> Date {
    guard let date = Format.parseDue(raw) else {
        throw TestFailure(message: "failed to parse fixed date \(raw)")
    }
    return date
}

// MARK: - Parsing tests

private func testParseFieldCountsAndInvalidLines() throws {
    let input = [
        "only-one-field",
        "two\tfields",
        "\t2026-12-23 10:00\tEmpty id",
        "no-title\t2026-12-23 10:00\t",
        "three-fields\t2026-12-23 10:00\tThree field item",
        "four-fields\t2026-12-23 11:00\tFour field item\tSome detail",
        "five-fields\t2026-12-23 12:00\tFive field item\tDetail field\tIgnored extra",
    ].joined(separator: "\n") + "\n"

    let reminders = ReminderParser.parseReminders(from: input)
    try expectEqual(reminders.count, 3, "valid reminder count")
    try expectEqual(reminders[0].id, "three-fields")
    try expectEqual(reminders[0].details, [])
    try expectEqual(reminders[1].id, "four-fields")
    try expectEqual(reminders[1].details, [.text("Some detail")])
    try expectEqual(reminders[2].id, "five-fields")
    try expectEqual(reminders[2].details, [.text("Detail field")])
}

private func testParseCRLFLines() throws {
    let input = "id-1\t2026-12-23 09:00\tFirst item\r\nid-2\t2026-12-23 10:00\tSecond item\tDetail text\r\n"
    let reminders = ReminderParser.parseReminders(from: input)
    try expectEqual(reminders.count, 2, "CRLF reminder count")
    try expectEqual(reminders[0].title, "First item")
    try expectEqual(reminders[1].title, "Second item")
    try expectEqual(reminders[1].details, [.text("Detail text")])
}

private func testParseDetailsAndCodeDetection() throws {
    let raw = "First paragraph. ;; Second paragraph. ;; `echo hello` ;;  ;; `open ~/file` ;; `single"
    let parts = ReminderParser.parseDetails(raw)
    try expectEqual(parts, [
        .text("First paragraph."),
        .text("Second paragraph."),
        .code("echo hello"),
        .code("open ~/file"),
        .text("`single"),
    ])

    try expectEqual(ReminderParser.parseDetails(""), [])
    try expectEqual(ReminderParser.parseDetails(" ;; "), [])
    try expectEqual(ReminderParser.parseDetails("`"), [.text("`")])
    try expectEqual(ReminderParser.parseDetails("``"), [.code("")])

    let reminder = Reminder(
        id: "r1",
        dueRaw: "2026-12-23 10:00",
        dueDate: Format.parseDue("2026-12-23 10:00"),
        title: "Test",
        details: [
            .text("Para 1"),
            .text("Para 2"),
            .code("cmd 1"),
            .code("cmd 2"),
            .text("Para 3"),
        ]
    )
    try expectEqual(reminder.detailRuns, [
        .text(["Para 1", "Para 2"]),
        .code("cmd 1"),
        .code("cmd 2"),
        .text(["Para 3"]),
    ])
}

private func testSortingByDueDate() throws {
    let input = [
        "later\t2026-12-25 09:00\tChristmas",
        "someday\tsomeday\tSomeday",
        "early\t2026-12-23 08:30\tEarly",
        "mid\t2026-12-23 14:00\tMid",
        "alpha\t0000-bad\tAlpha bad",
    ].joined(separator: "\n") + "\n"

    let reminders = ReminderParser.parseReminders(from: input)
    try expectEqual(reminders.map(\.id), ["alpha", "early", "mid", "later", "someday"])
}

// MARK: - isDue tests

private func testIsDueParseableAndUnparsable() throws {
    let now = try makeDate("2026-12-23 10:00")
    let nowRaw = Format.rawMinute(now)

    let exact = Reminder(id: "a", dueRaw: "2026-12-23 10:00", dueDate: Format.parseDue("2026-12-23 10:00"), title: "Exact", details: [])
    let past = Reminder(id: "b", dueRaw: "2026-12-23 09:59", dueDate: Format.parseDue("2026-12-23 09:59"), title: "Past", details: [])
    let future = Reminder(id: "c", dueRaw: "2026-12-23 10:01", dueDate: Format.parseDue("2026-12-23 10:01"), title: "Future", details: [])
    let someday = Reminder(id: "d", dueRaw: "someday", dueDate: nil, title: "Someday", details: [])
    let oldBad = Reminder(id: "e", dueRaw: "2025-99-99", dueDate: Format.parseDue("2025-99-99"), title: "Old bad", details: [])
    let feb30 = Reminder(id: "f", dueRaw: "2026-02-30 10:00", dueDate: Format.parseDue("2026-02-30 10:00"), title: "Feb 30", details: [])
    let unpadded = Reminder(id: "g", dueRaw: "2026-1-5 9:00", dueDate: Format.parseDue("2026-1-5 9:00"), title: "Unpadded", details: [])
    let emptyDueParsed = ReminderParser.parseReminders(from: "h\t\tEmpty due\n")[0]

    try expect(exact.isDue(at: now, nowRaw: nowRaw), "exact due minute should be due")
    try expect(past.isDue(at: now, nowRaw: nowRaw), "past minute should be due")
    try expect(!future.isDue(at: now, nowRaw: nowRaw), "future minute should not be due")
    try expect(!someday.isDue(at: now, nowRaw: nowRaw), "'someday' should not be due")
    try expect(!oldBad.isDue(at: now, nowRaw: nowRaw), "free-text unparsable date is never due")
    try expect(feb30.dueDate == nil && !feb30.isDue(at: now, nowRaw: nowRaw), "invalid calendar date does not roll over and is never due")
    try expect(unpadded.dueDate == nil && !unpadded.isDue(at: now, nowRaw: nowRaw), "unpadded date is free text and never due")
    try expectEqual(emptyDueParsed.dueRaw, "someday", "empty due reads as someday")
    try expect(!emptyDueParsed.isDue(at: now, nowRaw: nowRaw), "empty due is never due")
}

// MARK: - Schedule formatting tests

private func testScheduleStrings() throws {
    let now = try makeDate("2026-12-23 10:00")

    func sched(_ dueRaw: String) -> String {
        let r = Reminder(id: "x", dueRaw: dueRaw, dueDate: Format.parseDue(dueRaw), title: "T", details: [])
        return Format.schedule(for: r, now: now)
    }

    // Due now & overdue m/h/d
    try expectEqual(sched("2026-12-23 10:00"), "Due now", "exact minute")
    try expectEqual(sched("2026-12-23 09:45"), "Overdue by 15m", "overdue minutes")
    try expectEqual(sched("2026-12-23 08:00"), "Overdue by 2h", "overdue hours")
    try expectEqual(sched("2026-12-21 09:00"), "Overdue by 2d", "overdue days")

    // Upcoming: in m, in h, in 1 day, in N days
    try expectEqual(sched("2026-12-23 10:40"), "10:40 · In 40m", "in minutes")
    try expectEqual(sched("2026-12-23 13:00"), "13:00 · In 3h", "in hours")
    try expectEqual(sched("2026-12-24 11:30"), "11:30 · In 1 day", "in 1 day")
    try expectEqual(sched("2026-12-28 09:00"), "09:00 · In 5 days", "in N days")

    // Undated ("someday") reads as "No date"; other unparsable values return the raw string
    try expectEqual(sched("someday"), "No date", "undated")
    try expectEqual(sched("after the launch"), "after the launch", "unparsable raw")

    // Header date & weekday/monthDay
    try expectEqual(Format.headerDate(now), "Wednesday, December 23")
    try expectEqual(Format.compactHeaderDate(now), "Wednesday, Dec 23")
    try expectEqual(Format.weekday(now), "Wednesday")
    try expectEqual(Format.monthDay(now), "December 23")
}

private func testAgendaSummaryAndCodeCommands() throws {
    try expectEqual(Format.agendaSummary(due: 0, upcoming: 0), "Nothing scheduled")
    try expectEqual(Format.agendaSummary(due: 1, upcoming: 4), "1 due · 4 upcoming")
    try expectEqual(Format.agendaSummary(due: 0, upcoming: 3), "3 upcoming")
    try expectEqual(Format.agendaSummary(due: 2, upcoming: 0), "2 due")

    let now = try makeDate("2026-12-23 10:00")
    let input = [
        "due-1\t2026-12-23 08:00\tOverdue\tText ;; `cmd one` ;; `cmd two`",
        "today-1\t2026-12-23 14:00\tLater today",
        "tomorrow-1\t2026-12-24 09:00\tTomorrow",
    ].joined(separator: "\n") + "\n"
    let reminders = ReminderParser.parseReminders(from: input)
    let sections = ReminderSection.group(reminders, now: now)

    try expectEqual(Format.agendaSummary(for: sections), "1 due · 2 upcoming")
    try expectEqual(Format.agendaSummary(for: []), "Nothing scheduled")
    try expectEqual(reminders[0].codeCommands, ["cmd one", "cmd two"])
    try expectEqual(reminders[1].codeCommands, [])
}

// MARK: - Sections tests

private func testSectionsGrouping() throws {
    let now = try makeDate("2026-12-23 10:00")
    let input = [
        "due-1\t2026-12-23 08:00\tOverdue item",
        "today-1\t2026-12-23 14:30\tToday item",
        "tomorrow-1\t2026-12-24 09:00\tTomorrow item",
        "same-year-1\t2026-12-30 10:00\tDec 30 item",
        "same-year-2\t2026-12-30 16:00\tDec 30 second item",
        "next-year-1\t2027-01-01 11:00\tNew Year item",
        "later-1\tsomeday\tUnparsable item",
    ].joined(separator: "\n") + "\n"

    let reminders = ReminderParser.parseReminders(from: input)
    let sections = ReminderSection.group(reminders, now: now)

    try expectEqual(sections.map(\.title), [
        "Due",
        "Today",
        "Tomorrow",
        "Wednesday, Dec 30",
        "Friday, Jan 1, 2027",
        "Later",
    ], "section titles")

    try expectEqual(sections.map(\.isDue), [true, false, false, false, false, false], "isDue flags")
    try expectEqual(sections[3].reminders.map(\.id), ["same-year-1", "same-year-2"], "same day grouped")
    try expectEqual(sections[5].reminders.map(\.id), ["later-1"], "unparsable in Later")

    // Empty sections omitted
    let onlyTomorrow = ReminderParser.parseReminders(from: "t1\t2026-12-24 10:00\tOnly tomorrow\n")
    let sparseSections = ReminderSection.group(onlyTomorrow, now: now)
    try expectEqual(sparseSections.map(\.title), ["Tomorrow"], "omit empty sections")
}

// MARK: - removeReminder & reinsert tests

private func testRemoveReminderMiddleFirstLastAndMissing() throws {
    let line0 = "id-0\t2026-12-23 08:00\tFirst\tSep\u{2013}Oct baseline 19.9% ;; `cmd 0`"
    let line1 = "id-1\t2026-12-23 09:00\tMiddle\tDetails with unicode \u{2013} and tabs"
    let line2 = "id-2\t2026-12-23 10:00\tLast"
    let original = [line0, line1, line2].joined(separator: "\n") + "\n"

    // Missing id -> nil
    try expect(removeReminder(id: "does-not-exist", from: original) == nil, "missing id returns nil")

    // Remove middle -> first & last preserved byte-for-byte with trailing newline
    guard let mid = removeReminder(id: "id-1", from: original) else {
        throw TestFailure(message: "expected removal of id-1")
    }
    try expectEqual(mid.index, 1, "middle index")
    try expectEqual(mid.removedLine, line1, "removed middle line")
    let expectedAfterMid = line0 + "\n" + line2 + "\n"
    try expectEqual(Array(mid.text.utf8), Array(expectedAfterMid.utf8), "byte-for-byte after middle removal")

    // Remove first
    guard let first = removeReminder(id: "id-0", from: original) else {
        throw TestFailure(message: "expected removal of id-0")
    }
    try expectEqual(first.index, 0, "first index")
    try expectEqual(first.removedLine, line0, "removed first line")
    let expectedAfterFirst = line1 + "\n" + line2 + "\n"
    try expectEqual(Array(first.text.utf8), Array(expectedAfterFirst.utf8), "byte-for-byte after first removal")

    // Remove last
    guard let last = removeReminder(id: "id-2", from: original) else {
        throw TestFailure(message: "expected removal of id-2")
    }
    try expectEqual(last.index, 2, "last index")
    try expectEqual(last.removedLine, line2, "removed last line")
    let expectedAfterLast = line0 + "\n" + line1 + "\n"
    try expectEqual(Array(last.text.utf8), Array(expectedAfterLast.utf8), "byte-for-byte after last removal")

    // Remove last remaining line -> ""
    let single = line0 + "\n"
    guard let emptyRes = removeReminder(id: "id-0", from: single) else {
        throw TestFailure(message: "expected removal of sole line")
    }
    try expectEqual(emptyRes.index, 0)
    try expectEqual(emptyRes.text, "", "empty file string when last line removed")
}

private func testReinsertOriginalIndexClampedAndNoDuplicate() throws {
    let line0 = "id-0\t2026-12-23 08:00\tFirst\tSep\u{2013}Oct"
    let line1 = "id-1\t2026-12-23 09:00\tMiddle"
    let line2 = "id-2\t2026-12-23 10:00\tLast"
    let original = [line0, line1, line2].joined(separator: "\n") + "\n"

    // Remove middle and reinsert at original index -> identical byte-for-byte
    guard let removed = removeReminder(id: "id-1", from: original) else {
        throw TestFailure(message: "expected removal of id-1")
    }
    let restored = reinsert(line: removed.removedLine, at: removed.index, into: removed.text)
    try expectEqual(Array(restored.utf8), Array(original.utf8), "reinsert restores exact bytes")

    // No duplicate when id already exists
    let noDup = reinsert(line: "id-1\t2026-12-24 12:00\tDuplicate attempt", at: 0, into: original)
    try expectEqual(Array(noDup.utf8), Array(original.utf8), "no duplicate when id exists")

    // Clamped index into empty text and beyond end
    let intoEmpty = reinsert(line: line0, at: 5, into: "")
    try expectEqual(intoEmpty, line0 + "\n", "clamped insert into empty")

    let atNegative = reinsert(line: line0, at: -3, into: line1 + "\n")
    try expectEqual(atNegative, line0 + "\n" + line1 + "\n", "clamped negative index")

    let pastEnd = reinsert(line: line2, at: 99, into: line0 + "\n" + line1 + "\n")
    try expectEqual(pastEnd, original, "clamped past-end index")
}

// MARK: - ReminderLine & merge tests

private func testSanitizeField() throws {
    try expectEqual(ReminderLine.sanitizeField("  hello\tworld  "), "hello world", "tabs and trim")
    try expectEqual(ReminderLine.sanitizeField("line1\nline2\r\nline3\rline4"), "line1 line2 line3 line4", "newlines")
    try expectEqual(ReminderLine.sanitizeField("  multiple   \t\n  spaces   here "), "multiple spaces here", "collapse runs")
    try expectEqual(ReminderLine.sanitizeField("   \t\r\n  "), "", "whitespace only")
    try expectEqual(ReminderLine.sanitizeField(""), "", "empty")
    try expectEqual(ReminderLine.sanitizeField("Sep\u{2013}Oct  19.9%"), "Sep\u{2013}Oct 19.9%", "unicode preserved")
}

private func testMakeIDSluggingCapAndCollisionRetry() throws {
    // Normal ASCII title
    let basic = ReminderLine.makeID(
        title: "  Checkout report: refresh #2!  ",
        existingIDs: [],
        randomSuffix: { "abc123" }
    )
    try expectEqual(basic, "checkout-report-refresh-2-abc123", "basic slug")

    // Non-ASCII title (Persian) -> fallback "reminder"
    let persian = ReminderLine.makeID(
        title: "یادآوری خرید نان و شیر",
        existingIDs: [],
        randomSuffix: { "xyz789" }
    )
    try expectEqual(persian, "reminder-xyz789", "Persian title fallback")

    // Punctuation/whitespace only -> fallback "reminder"
    let symbols = ReminderLine.makeID(
        title: " --- !!! ??? ",
        existingIDs: [],
        randomSuffix: { "000111" }
    )
    try expectEqual(symbols, "reminder-000111", "symbols fallback")

    // 32-char cap
    let longExact = ReminderLine.makeID(
        title: "abcdefghijklmnopqrstuvwxyz0123456789extra",
        existingIDs: [],
        randomSuffix: { "s12345" }
    )
    try expectEqual(longExact, "abcdefghijklmnopqrstuvwxyz012345-s12345", "32-char cap exact")

    // 32-char cap where char 32 is a hyphen -> trimmed so slug does not end in '-'
    let longTrailingHyphen = ReminderLine.makeID(
        title: "a234567890123456789012345678901 nextword",
        existingIDs: [],
        randomSuffix: { "q9w8e7" }
    )
    try expectEqual(longTrailingHyphen, "a234567890123456789012345678901-q9w8e7", "32-char cap trims trailing hyphen")

    // Collision retry with deterministic sequence
    let suffixes = ["dup001", "dup002", "ok0003"]
    var nextIndex = 0
    let retried = ReminderLine.makeID(
        title: "Standup",
        existingIDs: ["standup-dup001", "standup-dup002"],
        randomSuffix: {
            let value = suffixes[nextIndex]
            nextIndex += 1
            return value
        }
    )
    try expectEqual(retried, "standup-ok0003", "collision retry")
    try expectEqual(nextIndex, 3, "suffix generator called 3 times")

    // Default random suffix produces 6 chars from a-z0-9
    let generated = ReminderLine.makeID(title: "Test", existingIDs: [])
    try expect(generated.hasPrefix("test-"), "default suffix prefix")
    let suffix = String(generated.dropFirst("test-".count))
    try expectEqual(suffix.count, 6, "default suffix length")
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789")
    try expect(suffix.allSatisfy { allowed.contains($0) }, "default suffix charset")
}

private func testMakeLineAndRoundTrip() throws {
    let date = try makeDate("2026-12-30 14:15")
    try expectEqual(ReminderLine.dueField(for: date), "2026-12-30 14:15", "dueField dated")
    try expectEqual(ReminderLine.dueField(for: nil), "someday", "dueField undated")
    try expectEqual(ReminderLine.undatedDue, "someday", "undatedDue constant")

    // With date, no notes -> 3 fields, no trailing tab
    let threeFields = ReminderLine.make(
        id: "review-pr-abc123",
        due: date,
        title: "  Review\tPR\n4821  ",
        notes: "",
        meta: .empty
    )
    try expectEqual(threeFields, "review-pr-abc123\t2026-12-30 14:15\tReview PR 4821", "3-field dated line")
    try expectEqual(threeFields.split(separator: "\t", omittingEmptySubsequences: false).count, 3, "exact 3 fields")

    // Undated, whitespace-only notes -> 3 fields with someday
    let undated = ReminderLine.make(
        id: "clean-up-111222",
        due: nil,
        title: "Clean up plugin",
        notes: "   \n\t\n  ",
        meta: .empty
    )
    try expectEqual(undated, "clean-up-111222\tsomeday\tClean up plugin", "3-field undated line")

    // With date and notes including command line in backticks -> parse(make(...)) round-trip
    let notes = """
    Fixes have run a full week.

      `open ~/projects/report.html`  
    Check\tgateway   errors.
    """
    let fourFields = ReminderLine.make(
        id: "checkout-report-a1b2c3",
        due: date,
        title: "Refresh checkout report",
        notes: notes,
        meta: .empty
    )
    // Spec §1 NotesCodec preserves blank lines, leading indentation, and internal spaces,
    // expands tabs to 4 spaces, and strips only trailing whitespace per line.
    try expectEqual(
        fourFields,
        "checkout-report-a1b2c3\t2026-12-30 14:15\tRefresh checkout report\tFixes have run a full week. ;;  ;;   `open ~/projects/report.html` ;; Check    gateway   errors.",
        "4-field line"
    )

    let parsed = ReminderParser.parseReminders(from: fourFields + "\n")
    try expectEqual(parsed.count, 1, "parsed count")
    try expectEqual(parsed[0].id, "checkout-report-a1b2c3")
    try expectEqual(parsed[0].dueRaw, "2026-12-30 14:15")
    try expectEqual(parsed[0].dueDate, date)
    try expectEqual(parsed[0].title, "Refresh checkout report")
    // Legacy parseDetails drops empty chunks and keeps each remaining raw chunk verbatim.
    try expectEqual(parsed[0].details, [
        .text("Fixes have run a full week."),
        .text("  `open ~/projects/report.html`"),
        .text("Check    gateway   errors."),
    ])
    try expectEqual(parsed[0].codeCommands, ["open ~/projects/report.html"])

    // Undated round-trip
    let parsedUndated = ReminderParser.parseReminders(from: undated + "\n")
    try expectEqual(parsedUndated.count, 1)
    try expectEqual(parsedUndated[0].dueRaw, "someday")
    try expectEqual(parsedUndated[0].dueDate, nil)
    try expectEqual(parsedUndated[0].details, [])
    try expectEqual(Format.schedule(for: parsedUndated[0], now: Date()), "No date", "undated shows No date")
    let freeText = ReminderParser.parseReminders(from: "mac-1\tnext quarter\tPlan\n")
    try expectEqual(Format.schedule(for: freeText[0], now: Date()), "next quarter", "free-text due shown as-is")

    // Raw due overload preserves free-text due string and falls back to someday when empty
    let rawLine = ReminderLine.make(
        id: "mac-custom-1",
        dueRaw: "  next   quarter  ",
        title: "Review roadmap",
        notes: "Bring Q1 numbers",
        meta: .empty
    )
    try expectEqual(
        rawLine,
        "mac-custom-1\tnext quarter\tReview roadmap\tBring Q1 numbers",
        "raw due string preserved"
    )
    let emptyRawLine = ReminderLine.make(
        id: "mac-custom-2",
        dueRaw: "   ",
        title: "Fallback someday",
        notes: "",
        meta: .empty
    )
    try expectEqual(
        emptyRawLine,
        "mac-custom-2\tsomeday\tFallback someday",
        "empty raw due falls back to someday"
    )

    // Composer date formatting
    let now = try makeDate("2026-12-24 10:00")
    let dec25 = try makeDate("2026-12-25 09:00")
    let jan1NextYear = try makeDate("2027-01-01 14:30")
    try expectEqual(Format.composerDate(dec25, relativeTo: now), "Friday, Dec 25 · 09:00", "composerDate same year")
    try expectEqual(Format.composerDate(jan1NextYear, relativeTo: now), "Friday, Jan 1, 2027 · 14:30", "composerDate next year")
}

private func testNotesDetailsRoundTrip() throws {
    let parts: [DetailPart] = [
        .text("First paragraph."),
        .code("swift test --filter Core"),
        .text("Second paragraph with unicode \u{2013} dash."),
        .code("open ~/file.txt"),
    ]
    let notes = ReminderLine.notesText(from: parts)
    try expectEqual(
        notes,
        "First paragraph.\n`swift test --filter Core`\nSecond paragraph with unicode \u{2013} dash.\n`open ~/file.txt`",
        "notesText formatting"
    )
    let detailsField = ReminderLine.detailsField(fromNotes: notes)
    let reparsed = ReminderParser.parseDetails(detailsField)
    try expectEqual(reparsed, parts, "notes <-> details round-trip")

    // Empty details
    try expectEqual(ReminderLine.notesText(from: []), "", "empty notesText")
    try expectEqual(ReminderLine.detailsField(fromNotes: ""), "", "empty detailsField")
}

private func testAppendAndReplaceReminder() throws {
    let line0 = "id-0\t2026-12-23 08:00\tFirst"
    let line1 = "id-1\t2026-12-23 09:00\tSecond\tDetail"
    let line2 = "id-2\tsomeday\tThird"

    // Append to empty
    try expectEqual(appendReminder(line: line0, to: ""), line0 + "\n", "append to empty")

    // Append to text without trailing newline
    try expectEqual(appendReminder(line: line1, to: line0), line0 + "\n" + line1 + "\n", "append without trailing newline")

    // Append to text with trailing newline
    let three = appendReminder(line: line2, to: line0 + "\n" + line1 + "\n")
    try expectEqual(three, line0 + "\n" + line1 + "\n" + line2 + "\n", "append with trailing newline")

    // Replace middle keeps order
    let updated1 = "id-1\t2026-12-24 10:00\tSecond edited\tNew detail"
    guard let replacedMid = replaceReminder(id: "id-1", with: updated1, in: three) else {
        throw TestFailure(message: "expected replace of id-1")
    }
    try expectEqual(replacedMid, line0 + "\n" + updated1 + "\n" + line2 + "\n", "replace middle preserves order")

    // Replace first
    let updated0 = "id-0\tsomeday\tFirst edited"
    guard let replacedFirst = replaceReminder(id: "id-0", with: updated0, in: three) else {
        throw TestFailure(message: "expected replace of id-0")
    }
    try expectEqual(replacedFirst, updated0 + "\n" + line1 + "\n" + line2 + "\n", "replace first preserves order")

    // Replace last
    let updated2 = "id-2\t2026-12-25 12:00\tThird edited"
    guard let replacedLast = replaceReminder(id: "id-2", with: updated2, in: three) else {
        throw TestFailure(message: "expected replace of id-2")
    }
    try expectEqual(replacedLast, line0 + "\n" + line1 + "\n" + updated2 + "\n", "replace last preserves order")

    // Replace missing -> nil
    try expect(replaceReminder(id: "missing", with: updated0, in: three) == nil, "replace missing returns nil")
    try expect(replaceReminder(id: "id-0", with: updated0, in: "") == nil, "replace in empty returns nil")
}

private func testMergeReminderTexts() throws {
    // Both empty
    let bothEmpty = mergeReminderTexts(folder: "", device: "")
    try expectEqual(bothEmpty.text, "", "both empty text")
    try expectEqual(bothEmpty.addedFromDevice, 0, "both empty count")

    // Empty folder, valid + invalid device lines
    let devOnly = [
        "bad-line",
        "only\ttwo",
        "\t2026-12-23 10:00\tNo id",
        "no-title\t2026-12-23 10:00\t",
        "d1\t2026-12-23 10:00\tDevice one",
        "d2\tsomeday\tDevice two\tSome note",
    ].joined(separator: "\n") + "\n"
    let fromDevice = mergeReminderTexts(folder: "", device: devOnly)
    try expectEqual(
        fromDevice.text,
        "d1\t2026-12-23 10:00\tDevice one\nd2\tsomeday\tDevice two\tSome note\n",
        "empty folder takes valid device lines"
    )
    try expectEqual(fromDevice.addedFromDevice, 2, "empty folder added count")

    // Empty device preserves folder verbatim (including order and non-standard lines)
    let folderVerbatim = "f2\t2026-12-25 09:00\tFolder two\nf1\t2026-12-23 09:00\tFolder one\t\n"
    let fromFolder = mergeReminderTexts(folder: folderVerbatim, device: "")
    try expectEqual(fromFolder.text, folderVerbatim, "empty device preserves folder verbatim")
    try expectEqual(fromFolder.addedFromDevice, 0, "empty device added count")

    // Union, id dedupe, content dedupe (incl. 3-field vs 4-field empty details), folder-wins conflict, invalid skipped
    let folder = [
        "shared-id\t2026-12-23 10:00\tFolder title\tFolder note",
        "mac-only\t2026-12-24 09:00\tBuy milk\t",
        "mac-noted\t2026-12-25 11:00\tSend report\tDetails here",
    ].joined(separator: "\n") + "\n"

    let device = [
        "shared-id\t2026-12-29 18:00\tDevice edited title\tDevice note", // same id -> folder wins
        "ios-dup-milk\t2026-12-24 09:00\tBuy milk",                      // same due+title+details ("") -> deduped
        "ios-dup-noted\t2026-12-25 11:00\tSend report\tDetails here",    // same due+title+details -> deduped
        "ios-same-title-diff-due\t2026-12-26 09:00\tBuy milk",           // different due -> kept
        "invalid-line-no-tabs",                                           // invalid -> skipped
        "ios-new\tsomeday\tCall dentist\tBring insurance card",          // unique -> kept
        "ios-dup-in-device\tsomeday\tCall dentist\tBring insurance card", // dup of newly added -> deduped
    ].joined(separator: "\n") + "\n"

    let merged = mergeReminderTexts(folder: folder, device: device)
    let expected = [
        "shared-id\t2026-12-23 10:00\tFolder title\tFolder note",
        "mac-only\t2026-12-24 09:00\tBuy milk\t",
        "mac-noted\t2026-12-25 11:00\tSend report\tDetails here",
        "ios-same-title-diff-due\t2026-12-26 09:00\tBuy milk",
        "ios-new\tsomeday\tCall dentist\tBring insurance card",
    ].joined(separator: "\n") + "\n"

    try expectEqual(merged.text, expected, "merged union with dedupe and folder-wins")
    try expectEqual(merged.addedFromDevice, 2, "addedFromDevice count")
}

private func testSameReminders() throws {
    let a = [
        "id-1\t2026-12-23 09:00\tFirst",
        "id-2\tsomeday\tSecond\tNote ;; `cmd`",
        "id-3\t2026-12-24 10:00\tThird\t",
    ].joined(separator: "\n") + "\n"

    // Different order, CRLF, 3-field instead of empty 4th field, plus an invalid line
    let b = [
        "id-3\t2026-12-24 10:00\tThird",
        "not-a-valid-line",
        "id-1\t2026-12-23 09:00\tFirst",
        "id-2\tsomeday\tSecond\tNote ;; `cmd`",
    ].joined(separator: "\r\n") + "\r\n"

    try expect(sameReminders(a, b), "same reminders regardless of order/CRLF/invalid lines")
    try expect(sameReminders("", ""), "both empty are same")
    try expect(sameReminders("", "invalid\n"), "empty and only-invalid are same")

    // Different title
    let diffTitle = a.replacingOccurrences(of: "First", with: "First changed")
    try expect(!sameReminders(a, diffTitle), "different title should differ")

    // Different id
    let diffID = a.replacingOccurrences(of: "id-1", with: "id-9")
    try expect(!sameReminders(a, diffID), "different id should differ")

    // Different details
    let diffDetails = a.replacingOccurrences(of: "`cmd`", with: "`cmd2`")
    try expect(!sameReminders(a, diffDetails), "different details should differ")

    // Missing one item
    let shorter = "id-1\t2026-12-23 09:00\tFirst\n"
    try expect(!sameReminders(a, shorter), "different count should differ")
}

// MARK: - CloudFreshness tests

private func testWaitForCurrentCopyImmediatelyCurrent() throws {
    var currentTime = Date(timeIntervalSinceReferenceDate: 1_000)
    var sleeps: [TimeInterval] = []
    var probes = 0

    let result = waitForCurrentCopy(
        timeout: 5,
        pollInterval: 0.25,
        probe: {
            probes += 1
            return .current
        },
        sleep: { interval in
            sleeps.append(interval)
            currentTime = currentTime.addingTimeInterval(interval)
        },
        now: { currentTime }
    )

    try expectEqual(result, .current, "immediate current result")
    try expectEqual(sleeps.count, 0, "zero sleeps when immediately current")
    try expectEqual(probes, 1, "probed once")
}

private func testWaitForCurrentCopyNotUbiquitous() throws {
    var currentTime = Date(timeIntervalSinceReferenceDate: 1_000)
    var sleeps = 0

    let result = waitForCurrentCopy(
        timeout: 5,
        pollInterval: 0.25,
        probe: { .notUbiquitous },
        sleep: { interval in
            sleeps += 1
            currentTime = currentTime.addingTimeInterval(interval)
        },
        now: { currentTime }
    )

    try expectEqual(result, .notCloud, "notUbiquitous maps to notCloud")
    try expectEqual(sleeps, 0, "zero sleeps for notUbiquitous")
}

private func testWaitForCurrentCopyBecomesCurrentAfterThreeSleeps() throws {
    let sequence: [CloudItemProbe] = [.notCurrent, .notCurrent, .notCurrent, .current]
    var index = 0
    var currentTime = Date(timeIntervalSinceReferenceDate: 1_000)
    var sleeps = 0

    let result = waitForCurrentCopy(
        timeout: 5,
        pollInterval: 0.25,
        probe: {
            let value = sequence[min(index, sequence.count - 1)]
            index += 1
            return value
        },
        sleep: { interval in
            sleeps += 1
            currentTime = currentTime.addingTimeInterval(interval)
        },
        now: { currentTime }
    )

    try expectEqual(result, .current, "eventual current result")
    try expectEqual(sleeps, 3, "exactly 3 sleeps")
}

private func testWaitForCurrentCopyTimesOut() throws {
    let start = Date(timeIntervalSinceReferenceDate: 1_000)
    var currentTime = start

    let result = waitForCurrentCopy(
        timeout: 2,
        pollInterval: 0.25,
        probe: { .notCurrent },
        sleep: { interval in
            currentTime = currentTime.addingTimeInterval(interval)
        },
        now: { currentTime }
    )

    let elapsed = currentTime.timeIntervalSince(start)
    try expectEqual(result, .timedOut, "always notCurrent times out")
    try expect(elapsed >= 2 && elapsed < 2.5, "elapsed time \(elapsed) should be >= 2 and < 2.5")
}

private func testWaitForCurrentCopyFailsAfterNotCurrent() throws {
    let sequence: [CloudItemProbe] = [.notCurrent, .failed("x")]
    var index = 0
    var currentTime = Date(timeIntervalSinceReferenceDate: 1_000)
    var sleeps = 0

    let result = waitForCurrentCopy(
        timeout: 5,
        pollInterval: 0.25,
        probe: {
            let value = sequence[min(index, sequence.count - 1)]
            index += 1
            return value
        },
        sleep: { interval in
            sleeps += 1
            currentTime = currentTime.addingTimeInterval(interval)
        },
        now: { currentTime }
    )

    try expectEqual(result, .failed("x"), "failed probe propagates error")
    try expectEqual(sleeps, 1, "one sleep before failure")
}

private func testSyncedTimestampFormatting() throws {
    let now = try makeDate("2026-12-24 20:45")
    let today = try makeDate("2026-12-24 20:41")
    let yesterday = try makeDate("2026-12-23 20:41")
    let lastYear = try makeDate("2025-12-23 20:41")

    try expectEqual(Format.syncedTimestamp(today, relativeTo: now), "Updated 20:41", "today synced timestamp")
    try expectEqual(Format.syncedTimestamp(yesterday, relativeTo: now), "Updated Dec 23, 20:41", "earlier same-year synced timestamp")
    try expectEqual(Format.syncedTimestamp(lastYear, relativeTo: now), "Updated Dec 23, 2025, 20:41", "prior-year synced timestamp")
}

// MARK: - CloudSyncFooter tests

private func testCloudSyncFooterNotCloudAndUpdated() throws {
    try expectEqual(
        cloudSyncFooter(download: .notCloud, upload: .notUbiquitous, secondsSinceLastLocalWrite: nil),
        nil,
        "notCloud + notUbiquitous returns nil"
    )
    try expectEqual(
        cloudSyncFooter(download: .notCloud, upload: .notUbiquitous, secondsSinceLastLocalWrite: 5),
        nil,
        "notCloud + notUbiquitous returns nil even after write"
    )
    try expectEqual(
        cloudSyncFooter(download: .current, upload: .uploaded, secondsSinceLastLocalWrite: nil),
        .updated,
        "current + uploaded -> updated"
    )
    try expectEqual(
        cloudSyncFooter(download: .current, upload: .uploaded, secondsSinceLastLocalWrite: 5),
        .updated,
        "current + uploaded after write -> updated"
    )
    try expectEqual(
        cloudSyncFooter(download: .notCloud, upload: .uploaded, secondsSinceLastLocalWrite: nil),
        .updated,
        "notCloud + uploaded -> updated"
    )
    try expectEqual(
        cloudSyncFooter(download: .current, upload: .notUbiquitous, secondsSinceLastLocalWrite: nil),
        .updated,
        "current + notUbiquitous -> updated"
    )
}

private func testCloudSyncFooterThirtySecondBoundary() throws {
    try expectEqual(
        cloudSyncFooter(download: .current, upload: .pending(isUploading: true), secondsSinceLastLocalWrite: 0),
        .uploading,
        "0s uploading -> uploading"
    )
    try expectEqual(
        cloudSyncFooter(download: .current, upload: .pending(isUploading: true), secondsSinceLastLocalWrite: 29),
        .uploading,
        "29s uploading -> uploading"
    )
    try expectEqual(
        cloudSyncFooter(download: .current, upload: .pending(isUploading: false), secondsSinceLastLocalWrite: 29),
        .uploading,
        "29s waiting to upload -> uploading"
    )
    try expectEqual(
        cloudSyncFooter(download: .current, upload: .pending(isUploading: true), secondsSinceLastLocalWrite: 31),
        .notUploaded,
        "31s uploading -> notUploaded"
    )
    try expectEqual(
        cloudSyncFooter(download: .current, upload: .pending(isUploading: false), secondsSinceLastLocalWrite: 31),
        .notUploaded,
        "31s waiting to upload -> notUploaded"
    )
    try expectEqual(
        cloudSyncFooter(download: .current, upload: .pending(isUploading: true), secondsSinceLastLocalWrite: nil),
        .notUploaded,
        "nil since-last-write while uploading -> notUploaded"
    )
    try expectEqual(
        cloudSyncFooter(download: .current, upload: .pending(isUploading: false), secondsSinceLastLocalWrite: nil),
        .notUploaded,
        "nil since-last-write while waiting -> notUploaded"
    )
    try expectEqual(
        cloudSyncFooter(download: .notCloud, upload: .pending(isUploading: true), secondsSinceLastLocalWrite: 5),
        .uploading,
        "notCloud + simulated uploading within 30s -> uploading"
    )
    try expectEqual(
        cloudSyncFooter(download: .notCloud, upload: .pending(isUploading: false), secondsSinceLastLocalWrite: nil),
        .notUploaded,
        "notCloud + simulated stuck -> notUploaded"
    )
}

private func testCloudSyncFooterPriorities() throws {
    // 1. upload failed beats download failed, download timed out, stale, uploading, updated
    try expectEqual(
        cloudSyncFooter(download: .failed("dl"), upload: .failed("ul"), secondsSinceLastLocalWrite: nil),
        .uploadFailed("ul"),
        "uploadFailed beats downloadFailed"
    )
    try expectEqual(
        cloudSyncFooter(download: .timedOut, upload: .failed("ul"), secondsSinceLastLocalWrite: 5),
        .uploadFailed("ul"),
        "uploadFailed beats downloadTimedOut"
    )
    try expectEqual(
        cloudSyncFooter(download: .current, upload: .failed("ul"), secondsSinceLastLocalWrite: 5),
        .uploadFailed("ul"),
        "uploadFailed beats current"
    )
    try expectEqual(
        cloudSyncFooter(download: .notCloud, upload: .failed("ul"), secondsSinceLastLocalWrite: nil),
        .uploadFailed("ul"),
        "uploadFailed beats notCloud"
    )

    // 2. download failed / timed out beat notUploaded, uploading, updated
    try expectEqual(
        cloudSyncFooter(download: .failed("dl"), upload: .pending(isUploading: false), secondsSinceLastLocalWrite: nil),
        .downloadFailed("dl"),
        "downloadFailed beats notUploaded (nil)"
    )
    try expectEqual(
        cloudSyncFooter(download: .failed("dl"), upload: .pending(isUploading: false), secondsSinceLastLocalWrite: 60),
        .downloadFailed("dl"),
        "downloadFailed beats notUploaded (60s)"
    )
    try expectEqual(
        cloudSyncFooter(download: .failed("dl"), upload: .pending(isUploading: true), secondsSinceLastLocalWrite: 5),
        .downloadFailed("dl"),
        "downloadFailed beats uploading"
    )
    try expectEqual(
        cloudSyncFooter(download: .failed("dl"), upload: .uploaded, secondsSinceLastLocalWrite: nil),
        .downloadFailed("dl"),
        "downloadFailed beats uploaded"
    )
    try expectEqual(
        cloudSyncFooter(download: .failed("dl"), upload: .notUbiquitous, secondsSinceLastLocalWrite: nil),
        .downloadFailed("dl"),
        "downloadFailed beats notUbiquitous"
    )
    try expectEqual(
        cloudSyncFooter(download: .timedOut, upload: .pending(isUploading: false), secondsSinceLastLocalWrite: nil),
        .downloadTimedOut,
        "downloadTimedOut beats notUploaded (nil)"
    )
    try expectEqual(
        cloudSyncFooter(download: .timedOut, upload: .pending(isUploading: false), secondsSinceLastLocalWrite: 60),
        .downloadTimedOut,
        "downloadTimedOut beats notUploaded (60s)"
    )
    try expectEqual(
        cloudSyncFooter(download: .timedOut, upload: .pending(isUploading: true), secondsSinceLastLocalWrite: 5),
        .downloadTimedOut,
        "downloadTimedOut beats uploading"
    )
    try expectEqual(
        cloudSyncFooter(download: .timedOut, upload: .uploaded, secondsSinceLastLocalWrite: nil),
        .downloadTimedOut,
        "downloadTimedOut beats uploaded"
    )
    try expectEqual(
        cloudSyncFooter(download: .timedOut, upload: .notUbiquitous, secondsSinceLastLocalWrite: nil),
        .downloadTimedOut,
        "downloadTimedOut beats notUbiquitous"
    )
}

// MARK: - V2 Shared Core tests

private func testNotesCodec() throws {
    // Empty and whitespace-only
    try expectEqual(NotesCodec.field(fromNotes: ""), "", "empty notes")
    try expectEqual(NotesCodec.field(fromNotes: "   \r\n\t\r\n  "), "", "whitespace-only notes")
    try expectEqual(NotesCodec.notes(fromField: ""), "", "empty field")

    // CRLF, CR, tabs -> 4 spaces, trailing whitespace stripped, leading/trailing blank lines dropped,
    // 2+ blank lines collapsed to one, indentation & internal spaces kept
    let messy = "\r\n  \r\n  indented  line   \r\n\tcode\there  \t\r\n\r\n\r\n\r\n  end   \r   \n"
    let field = NotesCodec.field(fromNotes: messy)
    try expectEqual(
        field,
        "  indented  line ;;     code    here ;;  ;;   end",
        "normalized field"
    )
    let decoded = NotesCodec.notes(fromField: field)
    try expectEqual(
        decoded,
        "  indented  line\n    code    here\n\n  end",
        "decoded normalized notes"
    )
    try expectEqual(NotesCodec.field(fromNotes: decoded), field, "idempotent re-encode")

    // Empty chunks round-trip
    let withBlank = "a\n\nb"
    try expectEqual(NotesCodec.field(fromNotes: withBlank), "a ;;  ;; b", "blank line becomes empty chunk")
    try expectEqual(NotesCodec.notes(fromField: "a ;;  ;; b"), withBlank, "empty chunk round-trips")

    // Legacy field
    try expectEqual(NotesCodec.notes(fromField: "a ;; `cmd` ;; b"), "a\n`cmd`\nb", "legacy field to notes")

    // Lossless round trip of markdown sample with nested list + indented fenced code block + table
    let markdownSample = """
    # Release checklist

    - Parent item
      - Child item
        - Grandchild item

    ```swift
    func greet() {
        let x = "  spaced  "
        print(x)
    }
    ```

    | Col A | Col B |
    | :--- | ---: |
    | 1 | 2 |
    """
    let encodedMD = NotesCodec.field(fromNotes: markdownSample)
    try expect(!encodedMD.contains("\n") && !encodedMD.contains("\t"), "no raw newline or tab in field")
    try expectEqual(NotesCodec.notes(fromField: encodedMD), markdownSample, "lossless markdown round-trip")
}

private func testReminderMetaEncodeDecodeAndSubtaskID() throws {
    // Empty -> ""
    try expectEqual(ReminderMeta.empty.isEmpty, true, "empty meta isEmpty")
    try expectEqual(ReminderMeta.empty.encodedField, "", "empty meta encodes to empty string")
    try expectEqual(ReminderMeta.decode(""), .empty, "empty string decodes to empty")

    // Exact encoded JSON (sorted keys, no escaped slashes)
    let sample = ReminderMeta(
        repeatRule: RepeatRule(unit: .week, every: 1),
        subtasks: [Subtask(id: "k3j9x2", title: "Buy milk", done: false)]
    )
    let expectedJSON = #"{"repeat":{"every":1,"unit":"week"},"subtasks":[{"done":false,"id":"k3j9x2","title":"Buy milk"}]}"#
    try expectEqual(sample.encodedField, expectedJSON, "exact sorted JSON")
    try expectEqual(ReminderMeta.decode(expectedJSON), sample, "decode exact JSON")
    try expect(!sample.isEmpty, "sample is not empty")

    // Invalid JSON -> empty
    try expectEqual(ReminderMeta.decode("not json"), .empty, "invalid JSON")
    try expectEqual(ReminderMeta.decode("{broken"), .empty, "truncated JSON")
    try expectEqual(ReminderMeta.decode("[1,2,3]"), .empty, "non-object JSON")
    try expectEqual(ReminderMeta.decode(#"{"repeat":{"every":0,"unit":"day"}}"#), .empty, "every < 1 ignored")
    try expectEqual(ReminderMeta.decode(#"{"repeat":{"every":1,"unit":"bogus"}}"#), .empty, "unknown unit ignored")

    // Special characters in subtask titles round-trip and never produce raw tab/newline
    let trickyTitle = "Tab\there\nNewline\rCR\"quote\"\\slash 🎉 خرید نان / شیر"
    let trickyMeta = ReminderMeta(
        repeatRule: nil,
        subtasks: [Subtask(id: "abc123", title: trickyTitle, done: true)]
    )
    let encodedTricky = trickyMeta.encodedField
    try expect(!encodedTricky.contains("\t"), "encoded meta never contains raw tab")
    try expect(!encodedTricky.contains("\n"), "encoded meta never contains raw newline")
    try expect(!encodedTricky.contains("\r"), "encoded meta never contains raw CR")
    try expectEqual(ReminderMeta.decode(encodedTricky), trickyMeta, "tricky subtask title round-trips")

    // Subtask.makeID uniqueness & charset
    var seen = Set<String>()
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789")
    for _ in 0..<200 {
        let id = Subtask.makeID(existing: seen)
        try expectEqual(id.count, 6, "subtask id length")
        try expect(id.allSatisfy { allowed.contains($0) }, "subtask id charset")
        try expect(!seen.contains(id), "subtask id unique")
        seen.insert(id)
    }
}

private func testReminderTSVLine() throws {
    // 3-field round trip
    let raw3 = "id-3\t2026-12-23 10:00\tThree fields"
    guard let parsed3 = ReminderTSVLine(line: raw3) else {
        throw TestFailure(message: "failed to parse 3-field line")
    }
    try expectEqual(parsed3.id, "id-3")
    try expectEqual(parsed3.due, "2026-12-23 10:00")
    try expectEqual(parsed3.title, "Three fields")
    try expectEqual(parsed3.notesField, "")
    try expectEqual(parsed3.meta, .empty)
    try expectEqual(parsed3.text, raw3, "3-field round trip")

    // 4-field round trip
    let raw4 = "id-4\t2026-12-23 11:00\tFour fields\tNote 1 ;; `cmd`"
    guard let parsed4 = ReminderTSVLine(line: raw4) else {
        throw TestFailure(message: "failed to parse 4-field line")
    }
    try expectEqual(parsed4.notesField, "Note 1 ;; `cmd`")
    try expectEqual(parsed4.meta, .empty)
    try expectEqual(parsed4.text, raw4, "4-field round trip")

    // 5-field round trip
    let meta = ReminderMeta(
        repeatRule: RepeatRule(unit: .day, every: 2),
        subtasks: [Subtask(id: "s1a2b3", title: "Step 1", done: false)]
    )
    let line5 = ReminderTSVLine(id: "id-5", due: "2026-12-24 09:00", title: "Five", notesField: "Hello", meta: meta)
    let raw5 = line5.text
    try expectEqual(raw5.split(separator: "\t", omittingEmptySubsequences: false).count, 5, "5 fields")
    try expectEqual(ReminderTSVLine(line: raw5), line5, "5-field round trip")

    // Meta without notes -> id\tdue\ttitle\t\t{...}
    let metaOnly = ReminderTSVLine(id: "id-m", due: "2026-12-24 09:00", title: "Meta only", notesField: "", meta: meta)
    try expectEqual(metaOnly.text, "id-m\t2026-12-24 09:00\tMeta only\t\t\(meta.encodedField)", "meta without notes")
    try expectEqual(ReminderTSVLine(line: metaOnly.text), metaOnly, "meta-only round trip")

    // 6+ fields does not crash
    let raw6 = "id-6\t2026-12-24 09:00\tSix\tNote\t\(meta.encodedField)\textra-field\tanother"
    guard let parsed6 = ReminderTSVLine(line: raw6) else {
        throw TestFailure(message: "failed to parse 6+ field line")
    }
    try expectEqual(parsed6.id, "id-6")
    try expectEqual(parsed6.meta, meta)

    // Invalid lines -> nil
    try expect(ReminderTSVLine(line: "only-one") == nil, "1 field nil")
    try expect(ReminderTSVLine(line: "two\tfields") == nil, "2 fields nil")
    try expect(ReminderTSVLine(line: "\t2026-12-24 09:00\tNo id") == nil, "empty id nil")
    try expect(ReminderTSVLine(line: "no-title\t2026-12-24 09:00\t") == nil, "empty title nil")
}

private func testRepeatRuleNextDueAndShortLabel() throws {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .autoupdatingCurrent

    // Daily: due 5 days ago -> first strictly after now
    let dailyRule = RepeatRule(unit: .day, every: 1)
    let due5Ago = try makeDate("2026-12-20 09:00")
    let nowDec25Morning = try makeDate("2026-12-25 08:00")
    try expectEqual(
        Format.rawMinute(dailyRule.nextDue(after: due5Ago, now: nowDec25Morning, calendar: cal)),
        "2026-12-25 09:00",
        "daily 5 days ago before 09:00 -> today 09:00"
    )
    let nowDec25After = try makeDate("2026-12-25 09:00")
    try expectEqual(
        Format.rawMinute(dailyRule.nextDue(after: due5Ago, now: nowDec25After, calendar: cal)),
        "2026-12-26 09:00",
        "daily strictly after now"
    )

    // Weekly
    let weeklyRule = RepeatRule(unit: .week, every: 1)
    try expectEqual(
        Format.rawMinute(weeklyRule.nextDue(after: try makeDate("2026-12-10 10:30"), now: try makeDate("2026-12-25 10:00"), calendar: cal)),
        "2026-12-31 10:30",
        "weekly catchup"
    )

    // Every 2 weeks
    let biweeklyRule = RepeatRule(unit: .week, every: 2)
    try expectEqual(
        Format.rawMinute(biweeklyRule.nextDue(after: try makeDate("2026-12-01 14:00"), now: try makeDate("2026-12-20 12:00"), calendar: cal)),
        "2026-12-29 14:00",
        "every 2 weeks"
    )

    // Due in the future -> due + 1 interval
    try expectEqual(
        Format.rawMinute(weeklyRule.nextDue(after: try makeDate("2027-01-10 09:00"), now: try makeDate("2026-12-25 09:00"), calendar: cal)),
        "2027-01-17 09:00",
        "future due advances by 1 interval"
    )

    // Monthly from 2027-01-31 09:00 (no drift!)
    let monthlyRule = RepeatRule(unit: .month, every: 1)
    let jan31 = try makeDate("2027-01-31 09:00")
    try expectEqual(
        Format.rawMinute(monthlyRule.nextDue(after: jan31, now: try makeDate("2027-02-01 08:00"), calendar: cal)),
        "2027-02-28 09:00",
        "monthly Jan 31 -> Feb 28"
    )
    try expectEqual(
        Format.rawMinute(monthlyRule.nextDue(after: jan31, now: try makeDate("2027-03-01 08:00"), calendar: cal)),
        "2027-03-31 09:00",
        "monthly Jan 31 -> Mar 31 without drift"
    )

    // Yearly from 2028-02-29
    let yearlyRule = RepeatRule(unit: .year, every: 1)
    let leapDay = try makeDate("2028-02-29 09:00")
    try expectEqual(
        Format.rawMinute(yearlyRule.nextDue(after: leapDay, now: try makeDate("2028-03-01 00:00"), calendar: cal)),
        "2029-02-28 09:00",
        "yearly leap day -> Feb 28 non-leap"
    )
    try expectEqual(
        Format.rawMinute(yearlyRule.nextDue(after: leapDay, now: try makeDate("2031-03-01 00:00"), calendar: cal)),
        "2032-02-29 09:00",
        "yearly leap day -> Feb 29 next leap year"
    )

    // Weekday from Friday 17:00 -> Monday 17:00
    let weekdayRule = RepeatRule(unit: .weekday, every: 1)
    let fri17 = try makeDate("2026-12-25 17:00") // Friday
    try expectEqual(
        Format.rawMinute(weekdayRule.nextDue(after: fri17, now: fri17, calendar: cal)),
        "2026-12-28 17:00",
        "weekday Friday 17:00 -> Monday 17:00"
    )

    // shortLabel strings
    try expectEqual(RepeatRule(unit: .day, every: 1).shortLabel, "Daily")
    try expectEqual(RepeatRule(unit: .weekday, every: 1).shortLabel, "Weekdays")
    try expectEqual(RepeatRule(unit: .weekday, every: 5).shortLabel, "Weekdays")
    try expectEqual(RepeatRule(unit: .week, every: 1).shortLabel, "Weekly")
    try expectEqual(RepeatRule(unit: .week, every: 2).shortLabel, "Every 2 weeks")
    try expectEqual(RepeatRule(unit: .month, every: 1).shortLabel, "Monthly")
    try expectEqual(RepeatRule(unit: .year, every: 1).shortLabel, "Yearly")
    try expectEqual(RepeatRule(unit: .day, every: 3).shortLabel, "Every 3 days")
    try expectEqual(RepeatRule(unit: .month, every: 4).shortLabel, "Every 4 months")
    try expectEqual(RepeatRule(unit: .year, every: 2).shortLabel, "Every 2 years")
}

private func testAdvancedForCompletionAndTogglingSubtask() throws {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .autoupdatingCurrent
    let now = try makeDate("2026-12-25 10:00")

    let repeatingMeta = ReminderMeta(
        repeatRule: RepeatRule(unit: .week, every: 1),
        subtasks: [
            Subtask(id: "st0001", title: "First", done: true),
            Subtask(id: "st0002", title: "Second", done: false),
        ]
    )
    let repeatingLine = ReminderTSVLine(
        id: "standup-1",
        due: "2026-12-25 09:00",
        title: "Weekly review",
        notesField: "Check metrics ;; `open ~/metrics`",
        meta: repeatingMeta
    )

    guard let advanced = repeatingLine.advancedForCompletion(now: now, calendar: cal) else {
        throw TestFailure(message: "expected advanced line for repeating reminder")
    }
    try expectEqual(advanced.line.id, "standup-1", "id preserved")
    try expectEqual(advanced.line.title, "Weekly review", "title preserved")
    try expectEqual(advanced.line.notesField, "Check metrics ;; `open ~/metrics`", "notes preserved")
    try expectEqual(advanced.line.due, "2027-01-01 09:00", "next due string")
    try expectEqual(Format.rawMinute(advanced.nextDue), "2027-01-01 09:00", "nextDue date")
    try expectEqual(advanced.line.meta.repeatRule, RepeatRule(unit: .week, every: 1), "repeat preserved")
    try expectEqual(advanced.line.meta.subtasks, [
        Subtask(id: "st0001", title: "First", done: false),
        Subtask(id: "st0002", title: "Second", done: false),
    ], "all subtasks reset to done=false")

    // Returns nil for undated / someday / free-text due / no repeat
    let somedayLine = ReminderTSVLine(id: "s1", due: "someday", title: "S", notesField: "", meta: repeatingMeta)
    try expect(somedayLine.advancedForCompletion(now: now, calendar: cal) == nil, "someday returns nil")

    let emptyDueLine = ReminderTSVLine(id: "s2", due: "", title: "S", notesField: "", meta: repeatingMeta)
    try expect(emptyDueLine.advancedForCompletion(now: now, calendar: cal) == nil, "empty due returns nil")

    let freeTextLine = ReminderTSVLine(id: "s3", due: "next quarter", title: "S", notesField: "", meta: repeatingMeta)
    try expect(freeTextLine.advancedForCompletion(now: now, calendar: cal) == nil, "free-text due returns nil")

    let nonRepeatingLine = ReminderTSVLine(
        id: "s4",
        due: "2026-12-25 09:00",
        title: "Once",
        notesField: "",
        meta: ReminderMeta(repeatRule: nil, subtasks: repeatingMeta.subtasks)
    )
    try expect(nonRepeatingLine.advancedForCompletion(now: now, calendar: cal) == nil, "no repeat returns nil")

    // togglingSubtask
    guard let toggled = repeatingLine.togglingSubtask(id: "st0002") else {
        throw TestFailure(message: "expected toggled line")
    }
    try expectEqual(toggled.id, repeatingLine.id)
    try expectEqual(toggled.due, repeatingLine.due)
    try expectEqual(toggled.title, repeatingLine.title)
    try expectEqual(toggled.notesField, repeatingLine.notesField)
    try expectEqual(toggled.meta.repeatRule, repeatingLine.meta.repeatRule)
    try expectEqual(toggled.meta.subtasks, [
        Subtask(id: "st0001", title: "First", done: true),
        Subtask(id: "st0002", title: "Second", done: true),
    ], "only target subtask flipped")

    guard let toggledBack = toggled.togglingSubtask(id: "st0001") else {
        throw TestFailure(message: "expected second toggle")
    }
    try expectEqual(toggledBack.meta.subtasks[0].done, false, "flipped true -> false")
    try expectEqual(toggledBack.meta.subtasks[1].done, true, "other subtask untouched")
    try expect(repeatingLine.togglingSubtask(id: "unknown") == nil, "unknown subtask id returns nil")
}

private func testMDParserConstructsAndCodeCommands() throws {
    // Headings (# .. ######) and non-heading #tag
    let headings = MDParser.parse("# H1\n## H2\n###### H6\n#not-a-heading")
    try expectEqual(headings, [
        .heading(level: 1, text: "H1"),
        .heading(level: 2, text: "H2"),
        .heading(level: 6, text: "H6"),
        .paragraph(["#not-a-heading"]),
    ], "headings")

    // Paragraph hard breaks & blank-line separation
    let paras = MDParser.parse("Line 1\nLine 2\n\nSecond para")
    try expectEqual(paras, [
        .paragraph(["Line 1", "Line 2"]),
        .paragraph(["Second para"]),
    ], "paragraphs")

    // Legacy command line vs inline code among text
    let cmdSample = MDParser.parse("Intro line\n`echo hello world`\nRun `echo inline` here\n`a` and `b`")
    try expectEqual(cmdSample, [
        .paragraph(["Intro line"]),
        .command("echo hello world"),
        .paragraph(["Run `echo inline` here", "`a` and `b`"]),
    ], "legacy command vs inline code")

    // Fenced code with language, preserved indentation, ~~~ fence, unclosed fence
    let fenced = MDParser.parse("""
    ```swift
    if true {
        print("hi")
    }
    ```

    ~~~bash
      echo indented
    ~~~

    ```python
    def unclosed():
        return 1
    """)
    try expectEqual(fenced, [
        .codeBlock(language: "swift", code: "if true {\n    print(\"hi\")\n}"),
        .codeBlock(language: "bash", code: "  echo indented"),
        .codeBlock(language: "python", code: "def unclosed():\n    return 1"),
    ], "fenced code blocks")

    // Unordered lists (-, *, +), ordered list start number, task items, 3-level nesting
    let unordered = MDParser.parse("- one\n* two\n+ three")
    try expectEqual(unordered, [
        .list(kind: .unordered, items: [
            MDListItem(text: "one"),
            MDListItem(text: "two"),
            MDListItem(text: "three"),
        ]),
    ], "unordered list")

    let orderedDot = MDParser.parse("3. third\n4. fourth")
    try expectEqual(orderedDot, [
        .list(kind: .ordered(start: 3), items: [
            MDListItem(text: "third"),
            MDListItem(text: "fourth"),
        ]),
    ], "ordered dot list with start")

    let orderedParen = MDParser.parse("5) fifth\n6) sixth")
    try expectEqual(orderedParen, [
        .list(kind: .ordered(start: 5), items: [
            MDListItem(text: "fifth"),
            MDListItem(text: "sixth"),
        ]),
    ], "ordered paren list with start")

    let tasks = MDParser.parse("- [ ] todo\n- [x] done\n- [X] also done")
    try expectEqual(tasks, [
        .list(kind: .unordered, items: [
            MDListItem(text: "todo", isTask: true, isChecked: false),
            MDListItem(text: "done", isTask: true, isChecked: true),
            MDListItem(text: "also done", isTask: true, isChecked: true),
        ]),
    ], "task items")

    let nested = MDParser.parse("""
    - level 1
      - level 2
        - level 3
      - level 2b
    - level 1b
    """)
    try expectEqual(nested, [
        .list(kind: .unordered, items: [
            MDListItem(text: "level 1", children: [
                .list(kind: .unordered, items: [
                    MDListItem(text: "level 2", children: [
                        .list(kind: .unordered, items: [
                            MDListItem(text: "level 3"),
                        ]),
                    ]),
                    MDListItem(text: "level 2b"),
                ]),
            ]),
            MDListItem(text: "level 1b"),
        ]),
    ], "3-level nested list")

    // Quotes including nested
    let quotes = MDParser.parse("> outer\n> > inner\n> > `nested cmd`")
    try expectEqual(quotes, [
        .quote([
            .paragraph(["outer"]),
            .quote([
                .paragraph(["inner"]),
                .command("nested cmd"),
            ]),
        ]),
    ], "nested block quotes")

    // Horizontal rules
    let rules = MDParser.parse("---\n\n***\n\n___")
    try expectEqual(rules, [.rule, .rule, .rule], "horizontal rules")

    // GFM table with alignments
    let table = MDParser.parse("""
    | Name | Score | Rank | Notes |
    | :--- | :---: | ---: | --- |
    | Alice | 95 | 1 | Top |
    | Bob | 88 | 2 | Good |
    """)
    try expectEqual(table, [
        .table(MDTable(
            headers: ["Name", "Score", "Rank", "Notes"],
            alignments: [.leading, .center, .trailing, .leading],
            rows: [
                ["Alice", "95", "1", "Top"],
                ["Bob", "88", "2", "Good"],
            ]
        )),
    ], "GFM table")

    // Image line (http/https only; non-http stays paragraph)
    let images = MDParser.parse("![Diagram](https://example.com/img.png)\n![Local](file:///tmp/a.png)")
    try expectEqual(images, [
        .image(alt: "Diagram", url: "https://example.com/img.png"),
        .paragraph(["![Local](file:///tmp/a.png)"]),
    ], "image block")

    // codeCommands collects command blocks and fenced code blocks (not inline code)
    let mixed = MDParser.parse("""
    Run `inline only` in text
    `cmd one`
    ```sh
    ls -la
    ```
    > `quoted cmd`
    """)
    try expectEqual(MDParser.codeCommands(in: mixed), ["cmd one", "ls -la", "quoted cmd"], "codeCommands")
}

private func testReminderLineMetaRoundTripAndMergeDiff() throws {
    let date = try makeDate("2026-12-30 09:00")
    let meta = ReminderMeta(
        repeatRule: RepeatRule(unit: .weekday, every: 1),
        subtasks: [
            Subtask(id: "st1111", title: "Check logs", done: false),
            Subtask(id: "st2222", title: "Reply to team", done: true),
        ]
    )
    let mdNotes = "## Steps\n\n- Check dashboard\n  - Confirm latency\n\n`open https://dash.example.com`"
    let line = ReminderLine.make(
        id: "ops-check-1",
        due: date,
        title: "Morning ops check",
        notes: mdNotes,
        meta: meta
    )

    let parsed = ReminderParser.parseReminders(from: line + "\n")
    try expectEqual(parsed.count, 1, "parsed count")
    try expectEqual(parsed[0].meta, meta, "meta round-trip")
    try expectEqual(parsed[0].repeatRule, meta.repeatRule, "repeatRule convenience")
    try expectEqual(parsed[0].subtasks, meta.subtasks, "subtasks convenience")
    try expectEqual(parsed[0].notes, mdNotes, "markdown notes round-trip")
    try expectEqual(parsed[0].codeCommands, ["open https://dash.example.com"], "codeCommands from markdown")

    // sameReminders and mergeReminderTexts treat changed subtask done as different content
    let metaFlipped = ReminderMeta(
        repeatRule: meta.repeatRule,
        subtasks: [
            Subtask(id: "st1111", title: "Check logs", done: true),
            Subtask(id: "st2222", title: "Reply to team", done: true),
        ]
    )
    let lineSameIDFlipped = ReminderLine.make(
        id: "ops-check-1",
        due: date,
        title: "Morning ops check",
        notes: mdNotes,
        meta: metaFlipped
    )
    try expect(!sameReminders(line + "\n", lineSameIDFlipped + "\n"), "sameReminders detects subtask done change")

    let lineOtherIDFlipped = ReminderLine.make(
        id: "ops-check-2",
        due: date,
        title: "Morning ops check",
        notes: mdNotes,
        meta: metaFlipped
    )
    let merged = mergeReminderTexts(folder: line + "\n", device: lineOtherIDFlipped + "\n")
    try expectEqual(merged.addedFromDevice, 1, "mergeReminderTexts treats subtask done change as different content")
}

// MARK: - ToneSynth, AlertProfile & AlarmIdentifier tests

private func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
    UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
}

private func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
    UInt32(data[offset])
        | (UInt32(data[offset + 1]) << 8)
        | (UInt32(data[offset + 2]) << 16)
        | (UInt32(data[offset + 3]) << 24)
}

private func readInt16LE(_ data: Data, at offset: Int) -> Int16 {
    Int16(bitPattern: readUInt16LE(data, at: offset))
}

private func testToneSynthWavData() throws {
    let minPeak = pow(10.0, -6.0 / 20.0) * Double(Int16.max) // -6 dBFS
    let maxPeak = Double(Int16.max)                           // 0 dBFS
    let edgeThreshold = Int(0.05 * Double(Int16.max))

    for tone in Tone.allCases {
        let wav = ToneSynth.wavData(for: tone)
        try expect(wav.count > 44, "\(tone): wav must have header + samples")

        // RIFF / WAVE / fmt / data markers
        let riff = String(decoding: wav[0..<4], as: UTF8.self)
        let wave = String(decoding: wav[8..<12], as: UTF8.self)
        let fmt = String(decoding: wav[12..<16], as: UTF8.self)
        let dataTag = String(decoding: wav[36..<40], as: UTF8.self)
        try expectEqual(riff, "RIFF", "\(tone) RIFF tag")
        try expectEqual(wave, "WAVE", "\(tone) WAVE tag")
        try expectEqual(fmt, "fmt ", "\(tone) fmt tag")
        try expectEqual(dataTag, "data", "\(tone) data tag")

        let chunkSize = readUInt32LE(wav, at: 4)
        let subchunk1Size = readUInt32LE(wav, at: 16)
        let audioFormat = readUInt16LE(wav, at: 20)
        let numChannels = readUInt16LE(wav, at: 22)
        let sampleRate = readUInt32LE(wav, at: 24)
        let byteRate = readUInt32LE(wav, at: 28)
        let blockAlign = readUInt16LE(wav, at: 32)
        let bitsPerSample = readUInt16LE(wav, at: 34)
        let dataSize = readUInt32LE(wav, at: 40)

        try expectEqual(Int(chunkSize), wav.count - 8, "\(tone) RIFF chunkSize")
        try expectEqual(subchunk1Size, 16, "\(tone) PCM subchunk1Size")
        try expectEqual(audioFormat, 1, "\(tone) PCM format")
        try expectEqual(numChannels, 1, "\(tone) mono")
        try expectEqual(sampleRate, 44_100, "\(tone) 44100 Hz")
        try expectEqual(byteRate, 88_200, "\(tone) byteRate")
        try expectEqual(blockAlign, 2, "\(tone) blockAlign")
        try expectEqual(bitsPerSample, 16, "\(tone) 16-bit")
        try expectEqual(Int(dataSize), wav.count - 44, "\(tone) dataSize")
        try expectEqual(Int(dataSize) % 2, 0, "\(tone) even data byte count")

        let sampleCount = Int(dataSize) / 2
        let durationSeconds = Double(sampleCount) / Double(sampleRate)
        try expect(durationSeconds > 0 && durationSeconds < 30.0, "\(tone) duration < 30s")
        if tone == .alarm {
            try expect(durationSeconds <= 8.0, "alarm duration <= 8s (got \(durationSeconds))")
        } else {
            try expect(durationSeconds <= 3.0, "\(tone) duration <= 3s (got \(durationSeconds))")
        }

        var peakAbs = 0
        var firstEdgeMax = 0
        var lastEdgeMax = 0
        for i in 0..<sampleCount {
            let s = readInt16LE(wav, at: 44 + i * 2)
            let a = abs(Int(s))
            if a > peakAbs { peakAbs = a }
            if i < 64 && a > firstEdgeMax { firstEdgeMax = a }
            if i >= sampleCount - 64 && a > lastEdgeMax { lastEdgeMax = a }
        }

        if tone == .silent {
            try expectEqual(peakAbs, 0, "silent tone must be all zeros")
        } else {
            try expect(
                Double(peakAbs) >= minPeak && Double(peakAbs) <= maxPeak,
                "\(tone) peak \(peakAbs) must be between -6 dBFS and 0 dBFS"
            )
            try expect(firstEdgeMax <= edgeThreshold, "\(tone) first 64 samples near zero (got \(firstEdgeMax))")
            try expect(lastEdgeMax <= edgeThreshold, "\(tone) last 64 samples near zero (got \(lastEdgeMax))")
        }
    }
}

private func testAlertProfileSignaturesAndSoundMapping() throws {
    var signatures = Set<String>()
    var total = 0
    for style in AlertStyle.allCases {
        for sound in AlertSound.allCases {
            for ring in [false, true] {
                let profile = AlertProfile(style: style, sound: sound, ringWhenSilent: ring)
                signatures.insert(profile.signature)
                total += 1
            }
        }
    }
    try expectEqual(signatures.count, total, "every (style, sound, ringWhenSilent) combination has a unique signature")

    // Sound mapping checks
    let defaultProfile = AlertProfile(style: .soundAndVibration, sound: .default, ringWhenSilent: false)
    try expectEqual(defaultProfile.notificationSound, .systemDefault, "default uses system default")
    try expectEqual(defaultProfile.soundFileName, nil, "default soundFileName is nil")
    try expectEqual(defaultProfile.alarmSoundFileName, nil, "default alarmSoundFileName is nil")

    let chimeProfile = AlertProfile(style: .soundAndVibration, sound: .chime, ringWhenSilent: false)
    try expectEqual(chimeProfile.notificationSound, .file("wr-chime.wav"), "chime notification sound")
    try expectEqual(chimeProfile.soundFileName, "wr-chime.wav", "chime soundFileName")
    try expectEqual(chimeProfile.alarmSoundFileName, "wr-chime.wav", "chime alarmSoundFileName")

    let alarmProfile = AlertProfile(style: .soundAndVibration, sound: .alarm, ringWhenSilent: true)
    try expectEqual(alarmProfile.soundFileName, "wr-alarm.wav", "alarm soundFileName")

    for sound in AlertSound.allCases {
        let vibrate = AlertProfile(style: .vibrateOnly, sound: sound, ringWhenSilent: false)
        try expectEqual(vibrate.notificationSound, .file("wr-silent.wav"), "vibrateOnly uses wr-silent.wav")
        try expectEqual(vibrate.soundFileName, "wr-silent.wav", "vibrateOnly soundFileName")

        let silent = AlertProfile(style: .silent, sound: sound, ringWhenSilent: false)
        try expectEqual(silent.notificationSound, .none, "silent uses none")
        try expectEqual(silent.soundFileName, nil, "silent soundFileName is nil")
    }
}

private func testDeterministicAlarmUUID() throws {
    let a1 = AlarmIdentifier.uuid(forReminderID: "standup-abc123", dueRaw: "2026-12-30 09:00")
    let a2 = AlarmIdentifier.uuid(forReminderID: "standup-abc123", dueRaw: "2026-12-30 09:00")
    let diffDue = AlarmIdentifier.uuid(forReminderID: "standup-abc123", dueRaw: "2026-12-30 09:01")
    let diffID = AlarmIdentifier.uuid(forReminderID: "standup-xyz999", dueRaw: "2026-12-30 09:00")

    try expectEqual(a1, a2, "same id+due produces same UUID")
    try expect(a1 != diffDue, "different due produces different UUID")
    try expect(a1 != diffID, "different id produces different UUID")
    try expect(diffDue != diffID, "distinct inputs produce distinct UUIDs")
}

// MARK: - MarkdownEditing, settingSubtask & fresh-line transform tests

private func rangeOf(_ needle: String, in haystack: String) throws -> Range<String.Index> {
    guard let r = haystack.range(of: needle) else {
        throw TestFailure(message: "could not find '\(needle)' in '\(haystack)'")
    }
    return r
}

private func testMarkdownEditingWrapAndCursor() throws {
    // Wrap selection for bold, italic, strikethrough, inlineCode
    let base = "hello world"
    let sel = try rangeOf("world", in: base)

    let bold = MarkdownEditing.apply(.bold, to: base, selection: sel)
    try expectEqual(bold.text, "hello **world**", "bold wrap")
    try expectEqual(String(bold.text[bold.selection]), "world", "bold inner selection")

    let italic = MarkdownEditing.apply(.italic, to: base, selection: sel)
    try expectEqual(italic.text, "hello _world_", "italic wrap")
    try expectEqual(String(italic.text[italic.selection]), "world", "italic inner selection")

    let strike = MarkdownEditing.apply(.strikethrough, to: base, selection: sel)
    try expectEqual(strike.text, "hello ~~world~~", "strikethrough wrap")
    try expectEqual(String(strike.text[strike.selection]), "world", "strikethrough inner selection")

    let code = MarkdownEditing.apply(.inlineCode, to: base, selection: sel)
    try expectEqual(code.text, "hello `world`", "inlineCode wrap")
    try expectEqual(String(code.text[code.selection]), "world", "inlineCode inner selection")

    // Empty selection: insert syntax at cursor and place cursor inside
    let emptyText = "ab"
    let mid = emptyText.index(after: emptyText.startIndex)
    let cursorRange = mid..<mid

    let boldCursor = MarkdownEditing.apply(.bold, to: emptyText, selection: cursorRange)
    try expectEqual(boldCursor.text, "a****b", "bold insert at cursor")
    try expect(boldCursor.selection.isEmpty, "bold cursor empty")
    try expectEqual(boldCursor.text.distance(from: boldCursor.text.startIndex, to: boldCursor.selection.lowerBound), 3, "bold cursor inside **|**")

    let italicCursor = MarkdownEditing.apply(.italic, to: emptyText, selection: cursorRange)
    try expectEqual(italicCursor.text, "a__b", "italic insert at cursor")
    try expectEqual(italicCursor.text.distance(from: italicCursor.text.startIndex, to: italicCursor.selection.lowerBound), 2, "italic cursor inside _|_")

    let strikeCursor = MarkdownEditing.apply(.strikethrough, to: emptyText, selection: cursorRange)
    try expectEqual(strikeCursor.text, "a~~~~b", "strike insert at cursor")
    try expectEqual(strikeCursor.text.distance(from: strikeCursor.text.startIndex, to: strikeCursor.selection.lowerBound), 3, "strike cursor inside ~~|~~")

    let codeCursor = MarkdownEditing.apply(.inlineCode, to: emptyText, selection: cursorRange)
    try expectEqual(codeCursor.text, "a``b", "code insert at cursor")
    try expectEqual(codeCursor.text.distance(from: codeCursor.text.startIndex, to: codeCursor.selection.lowerBound), 2, "code cursor inside `|`")
}

private func testMarkdownEditingLinePrefixes() throws {
    let multi = "first\nsecond\nthird"
    let fullRange = multi.startIndex..<multi.endIndex

    let bullet = MarkdownEditing.apply(.bulletList, to: multi, selection: fullRange)
    try expectEqual(bullet.text, "- first\n- second\n- third", "bullet multi-line")

    let numbered = MarkdownEditing.apply(.numberedList, to: multi, selection: fullRange)
    try expectEqual(numbered.text, "1. first\n2. second\n3. third", "numbered multi-line 1., 2., 3.")

    let checkbox = MarkdownEditing.apply(.checkbox, to: multi, selection: fullRange)
    try expectEqual(checkbox.text, "- [ ] first\n- [ ] second\n- [ ] third", "checkbox multi-line")

    let quote = MarkdownEditing.apply(.quote, to: multi, selection: fullRange)
    try expectEqual(quote.text, "> first\n> second\n> third", "quote multi-line")

    let heading = MarkdownEditing.apply(.heading, to: multi, selection: fullRange)
    try expectEqual(heading.text, "## first\n## second\n## third", "heading multi-line")

    // Partial selection across lines 2 and 3 only (leaving line 1 untouched)
    let partialStart = try rangeOf("cond", in: multi).lowerBound
    let partialEnd = try rangeOf("thi", in: multi).upperBound
    let partialNumbered = MarkdownEditing.apply(.numberedList, to: multi, selection: partialStart..<partialEnd)
    try expectEqual(partialNumbered.text, "first\n1. second\n2. third", "partial multi-line numbered")

    // Empty cursor on empty text inserts prefix and places cursor after prefix
    let emptyBullet = MarkdownEditing.apply(.checkbox, to: "", selection: "".startIndex..<"".endIndex)
    try expectEqual(emptyBullet.text, "- [ ] ", "empty checkbox insert")
    try expectEqual(emptyBullet.selection, emptyBullet.text.endIndex..<emptyBullet.text.endIndex, "cursor after checkbox prefix")
}

private func testMarkdownEditingCodeBlockAndLink() throws {
    // Code block on empty string -> own lines, cursor on middle blank line
    let emptyCode = MarkdownEditing.apply(.codeBlock, to: "", selection: "".startIndex..<"".endIndex)
    try expectEqual(emptyCode.text, "```\n\n```", "empty code block")
    try expect(emptyCode.selection.isEmpty, "code block empty selection")
    try expectEqual(
        emptyCode.text.distance(from: emptyCode.text.startIndex, to: emptyCode.selection.lowerBound),
        4,
        "cursor inside code block middle line"
    )

    // Code block in middle of inline text -> gets leading and trailing newlines
    let midText = "beforeafter"
    let midCursor = midText.index(midText.startIndex, offsetBy: 6)
    let midCode = MarkdownEditing.apply(.codeBlock, to: midText, selection: midCursor..<midCursor)
    try expectEqual(midCode.text, "before\n```\n\n```\nafter", "code block inserted on own lines")
    try expectEqual(
        midCode.text.distance(from: midCode.text.startIndex, to: midCode.selection.lowerBound),
        11,
        "cursor on middle line inside inserted code block"
    )

    // Code block wrapping selected text
    let wrapBase = "Intro\necho hi\nOutro"
    let sel = try rangeOf("echo hi", in: wrapBase)
    let wrappedCode = MarkdownEditing.apply(.codeBlock, to: wrapBase, selection: sel)
    try expectEqual(wrappedCode.text, "Intro\n```\necho hi\n```\nOutro", "code block wraps selection on own lines")
    try expectEqual(String(wrappedCode.text[wrappedCode.selection]), "echo hi", "code block inner selection")

    // Link with selection -> [sel](url) with url selected
    let linkBase = "See docs here"
    let linkSel = try rangeOf("docs", in: linkBase)
    let linked = MarkdownEditing.apply(.link, to: linkBase, selection: linkSel)
    try expectEqual(linked.text, "See [docs](url) here", "link wraps selection")
    try expectEqual(String(linked.text[linked.selection]), "url", "link selects url placeholder")

    // Link without selection -> [](url) with cursor inside []
    let emptyLink = MarkdownEditing.apply(.link, to: "", selection: "".startIndex..<"".endIndex)
    try expectEqual(emptyLink.text, "[](url)", "empty link syntax")
    try expect(emptyLink.selection.isEmpty, "empty link cursor")
    try expectEqual(
        emptyLink.text.distance(from: emptyLink.text.startIndex, to: emptyLink.selection.lowerBound),
        1,
        "cursor inside []"
    )
}

private func testSettingSubtask() throws {
    let original = ReminderTSVLine(
        id: "standup-1",
        due: "2026-12-27 09:30",
        title: "Stand-up",
        notesField: "Line 1 ;; Line 2",
        meta: ReminderMeta(
            repeatRule: RepeatRule(unit: .weekday, every: 1),
            subtasks: [
                Subtask(id: "s1aaaa", title: "Collect updates", done: false),
                Subtask(id: "s2bbbb", title: "Post in #team", done: true),
            ]
        )
    )

    // Set false -> true
    guard let setTrue = original.settingSubtask(id: "s1aaaa", done: true) else {
        throw TestFailure(message: "expected settingSubtask to succeed for s1aaaa")
    }
    try expectEqual(setTrue.meta.subtasks[0].done, true, "s1aaaa set to true")
    try expectEqual(setTrue.meta.subtasks[1].done, true, "s2bbbb untouched")
    try expectEqual(setTrue.id, original.id, "id untouched")
    try expectEqual(setTrue.due, original.due, "due untouched")
    try expectEqual(setTrue.title, original.title, "title untouched")
    try expectEqual(setTrue.notesField, original.notesField, "notesField untouched")
    try expectEqual(setTrue.meta.repeatRule, original.meta.repeatRule, "repeatRule untouched")

    // Idempotent: setting true -> true produces identical line
    guard let setTrueAgain = setTrue.settingSubtask(id: "s1aaaa", done: true) else {
        throw TestFailure(message: "expected idempotent settingSubtask to succeed")
    }
    try expectEqual(setTrueAgain, setTrue, "settingSubtask true->true is idempotent")

    // Set true -> false
    guard let setFalse = setTrue.settingSubtask(id: "s2bbbb", done: false) else {
        throw TestFailure(message: "expected settingSubtask to succeed for s2bbbb")
    }
    try expectEqual(setFalse.meta.subtasks[0].done, true, "s1aaaa stays true")
    try expectEqual(setFalse.meta.subtasks[1].done, false, "s2bbbb set to false")

    // Unknown id -> nil
    try expect(original.settingSubtask(id: "unknown", done: true) == nil, "unknown subtask id returns nil")

    // Reminder.hasDetails is true when notes are empty but subtasks exist
    let subtasksOnlyLine = ReminderLine.make(
        id: "only-subtasks-1",
        due: nil,
        title: "Checklist only",
        notes: "",
        meta: ReminderMeta(repeatRule: nil, subtasks: [Subtask(id: "a1b2c3", title: "Step 1", done: false)])
    )
    let parsed = ReminderParser.parseReminders(from: subtasksOnlyLine + "\n")
    try expectEqual(parsed.count, 1)
    try expect(parsed[0].hasDetails, "hasDetails true when subtasks non-empty")
}

private func testFreshLineTransformPreservesConcurrentEdits() throws {
    // Initial snapshot seen on iPhone before Mac edits notes
    let meta = ReminderMeta(
        repeatRule: RepeatRule(unit: .day, every: 1),
        subtasks: [
            Subtask(id: "s1aaaa", title: "Collect updates", done: false),
            Subtask(id: "s2bbbb", title: "Post in #team", done: false),
        ]
    )
    let otherLine = "other-1\tsomeday\tOther item\tKeep me"

    // Mac updates notes on disk after iPhone took its snapshot
    let macEditedLine = ReminderTSVLine(
        id: "standup-1",
        due: "2026-12-27 09:30",
        title: "Stand-up",
        notesField: "Updated on Mac: **important** ;; - New item",
        meta: meta
    ).text
    let diskAfterMacEdit = [macEditedLine, otherLine].joined(separator: "\n") + "\n"

    // 1. iPhone applies settingSubtask to the fresh file -> newer Mac notes are preserved
    guard let afterSubtask1 = mutateReminderLine(
        id: "standup-1",
        in: diskAfterMacEdit,
        transform: { $0.settingSubtask(id: "s1aaaa", done: true) }
    ) else {
        throw TestFailure(message: "expected mutateReminderLine for s1aaaa to succeed")
    }
    try expectEqual(afterSubtask1.oldLine, macEditedLine, "oldLine captures fresh Mac line")

    // 2. Rapid second subtask tap applies to the newly written file -> both subtasks AND Mac notes preserved
    guard let afterSubtask2 = mutateReminderLine(
        id: "standup-1",
        in: afterSubtask1.text,
        transform: { $0.settingSubtask(id: "s2bbbb", done: true) }
    ) else {
        throw TestFailure(message: "expected mutateReminderLine for s2bbbb to succeed")
    }
    let afterBoth = ReminderParser.parseReminders(from: afterSubtask2.text)
    try expectEqual(afterBoth.count, 2, "both lines preserved")
    guard let standupAfterBoth = afterBoth.first(where: { $0.id == "standup-1" }) else {
        throw TestFailure(message: "standup-1 missing")
    }
    try expectEqual(standupAfterBoth.notes, "Updated on Mac: **important**\n- New item", "Mac notes preserved across subtask mutations")
    try expectEqual(standupAfterBoth.subtasks.map(\.done), [true, true], "both rapid subtask toggles persisted")

    // 3. Repeating completion applied to fresh file -> advances due, resets subtasks, keeps newer Mac notes
    let now = try makeDate("2026-12-27 10:00")
    guard let afterAdvance = mutateReminderLine(
        id: "standup-1",
        in: afterSubtask2.text,
        transform: { $0.advancedForCompletion(now: now)?.line }
    ) else {
        throw TestFailure(message: "expected mutateReminderLine advance to succeed")
    }
    let afterAdvanceParsed = ReminderParser.parseReminders(from: afterAdvance.text)
    guard let advanced = afterAdvanceParsed.first(where: { $0.id == "standup-1" }) else {
        throw TestFailure(message: "standup-1 missing after advance")
    }
    try expectEqual(advanced.dueRaw, "2026-12-28 09:30", "advanced due date")
    try expectEqual(advanced.notes, "Updated on Mac: **important**\n- New item", "Mac notes preserved on repeat advance")
    try expectEqual(advanced.subtasks.map(\.done), [false, false], "subtasks reset on repeat advance")
    try expectEqual(advanced.repeatRule, RepeatRule(unit: .day, every: 1), "repeat rule kept")

    // 4. Undo of advance via replaceReminder(oldLine) restores exact prior line (including subtasks and Mac notes)
    guard let undoneText = replaceReminder(id: "standup-1", with: afterAdvance.oldLine, in: afterAdvance.text) else {
        throw TestFailure(message: "expected replaceReminder undo to succeed")
    }
    try expectEqual(undoneText, afterSubtask2.text, "undo restores exact prior file bytes")

    // 5. Missing id or nil transform returns nil
    try expect(
        mutateReminderLine(id: "gone", in: diskAfterMacEdit, transform: { $0.settingSubtask(id: "s1aaaa", done: true) }) == nil,
        "missing reminder returns nil"
    )
    try expect(
        mutateReminderLine(id: "standup-1", in: diskAfterMacEdit, transform: { $0.settingSubtask(id: "gone", done: true) }) == nil,
        "missing subtask returns nil"
    )
}

// MARK: - CompletedLog & completedAt tests

private func testCompletedMetaRoundTripAndActiveIsolation() throws {
    // Meta with ONLY completedAt: isEmpty stays true (active fields empty),
    // but encodedField STILL encodes completedAt!
    let completedOnly = ReminderMeta(repeatRule: nil, subtasks: [], completedAt: "2026-12-28 14:05")
    try expectEqual(completedOnly.isEmpty, true, "completedAt-only meta keeps isEmpty == true for active checks")
    try expectEqual(completedOnly.encodedField, #"{"completedAt":"2026-12-28 14:05"}"#, "completedAt-only meta encodes")

    let decodedOnly = ReminderMeta.decode(completedOnly.encodedField)
    try expectEqual(decodedOnly, completedOnly, "completedAt-only round-trip")
    try expectEqual(decodedOnly.completedAt, "2026-12-28 14:05")

    // Meta with completedAt + subtasks
    let withSubtasks = ReminderMeta(
        repeatRule: nil,
        subtasks: [Subtask(id: "a1b2c3", title: "Step 1", done: true)],
        completedAt: "2026-12-28 14:05"
    )
    try expectEqual(withSubtasks.isEmpty, false, "meta with subtasks is not empty")
    let encodedWithSubtasks = withSubtasks.encodedField
    try expectEqual(
        encodedWithSubtasks,
        #"{"completedAt":"2026-12-28 14:05","subtasks":[{"done":true,"id":"a1b2c3","title":"Step 1"}]}"#,
        "sorted keys with completedAt and subtasks"
    )
    try expectEqual(ReminderMeta.decode(encodedWithSubtasks), withSubtasks, "completedAt + subtasks round-trip")

    // Empty string completedAt normalizes to nil and does not encode
    let blankCompletedAt = ReminderMeta(repeatRule: nil, subtasks: [], completedAt: "")
    try expectEqual(blankCompletedAt.completedAt, nil, "empty completedAt normalized to nil")
    try expectEqual(blankCompletedAt.encodedField, "", "empty meta encodes empty")

    // ReminderLine.make MUST strip completedAt so it never leaks into active reminders
    let activeLine1 = ReminderLine.make(
        id: "task-1",
        dueRaw: "2026-12-28 10:00",
        title: "Active task",
        notes: "Note",
        meta: completedOnly
    )
    try expectEqual(activeLine1, "task-1\t2026-12-28 10:00\tActive task\tNote", "completedAt stripped from active ReminderLine.make")

    let activeLine2 = ReminderLine.make(
        id: "task-2",
        due: try makeDate("2026-12-28 10:00"),
        title: "Active with subtasks",
        notes: "",
        meta: withSubtasks
    )
    guard let parsed2 = ReminderTSVLine(line: activeLine2) else {
        throw TestFailure(message: "failed to parse activeLine2")
    }
    try expectEqual(parsed2.meta.completedAt, nil, "completedAt stripped while keeping subtasks")
    try expectEqual(parsed2.meta.subtasks.count, 1, "subtasks preserved")
}

private func testCompletedLogEntryAppendRemoveAndSort() throws {
    let completedTime1 = try makeDate("2026-12-28 14:05")
    let completedTime2 = try makeDate("2026-12-28 16:30")
    let completedTime3 = try makeDate("2026-12-27 09:15")

    // Repeating reminder snapshot: keeps OLD due, drops repeat rule, preserves notes & subtasks
    let repeatingLine = ReminderTSVLine(
        id: "standup-a1b2c3",
        due: "2026-12-28 09:30",
        title: "Send stand-up notes",
        notesField: "Summary ;; - item 1",
        meta: ReminderMeta(
            repeatRule: RepeatRule(unit: .weekday, every: 1),
            subtasks: [
                Subtask(id: "s1aaaa", title: "Collect", done: true),
                Subtask(id: "s2bbbb", title: "Post", done: false),
            ]
        )
    )
    let snapRepeating = CompletedLog.entry(for: repeatingLine, completedAt: completedTime1)
    try expectEqual(snapRepeating.id, "standup-a1b2c3", "repeating snapshot keeps id")
    try expectEqual(snapRepeating.due, "2026-12-28 09:30", "repeating snapshot keeps old due")
    try expectEqual(snapRepeating.title, "Send stand-up notes")
    try expectEqual(snapRepeating.notesField, "Summary ;; - item 1")
    try expectEqual(snapRepeating.meta.repeatRule, nil, "repeating snapshot drops repeat rule")
    try expectEqual(snapRepeating.meta.subtasks.count, 2, "repeating snapshot keeps subtasks")
    try expectEqual(snapRepeating.meta.completedAt, "2026-12-28 14:05")

    // Non-repeating undated reminder snapshot
    let undatedLine = ReminderTSVLine(
        id: "plan-q1",
        due: "someday",
        title: "Plan Q1",
        notesField: "",
        meta: .empty
    )
    let snapUndated = CompletedLog.entry(for: undatedLine, completedAt: completedTime2)
    try expectEqual(snapUndated.due, "someday")
    try expectEqual(snapUndated.meta.completedAt, "2026-12-28 16:30")
    try expect(snapUndated.text.contains(#"{"completedAt":"2026-12-28 16:30"}"#), "undated completed line encodes meta")

    // Older entry from yesterday
    let yesterdayLine = ReminderTSVLine(
        id: "review-pr",
        due: "2026-12-27 09:00",
        title: "Review PR",
        notesField: "Looks good",
        meta: .empty
    )
    let snapYesterday = CompletedLog.entry(for: yesterdayLine, completedAt: completedTime3)

    // Unparsable completedAt entry
    let unparsableLine = "legacy-1\t2026-12-20 08:00\tLegacy entry\t\t{\"completedAt\":\"not-a-date\"}"
    let missingDateLine = "legacy-2\t2026-12-20 09:00\tNo completedAt"

    // Appending keeps newest last in the file
    var text = ""
    text = CompletedLog.appending(snapYesterday.text, to: text)
    text = CompletedLog.appending(unparsableLine, to: text)
    text = CompletedLog.appending(snapRepeating.text, to: text)
    text = CompletedLog.appending(missingDateLine, to: text)
    text = CompletedLog.appending(snapUndated.text, to: text)

    let rawLines = CompletedLog.splitLines(text)
    try expectEqual(rawLines.count, 5, "5 lines appended")
    try expectEqual(rawLines.first, snapYesterday.text, "first appended is first in file")
    try expectEqual(rawLines.last, snapUndated.text, "newest appended is last in file")

    // entries(in:) sorted by completedAt descending, unparsable last
    let entries = CompletedLog.entries(in: text)
    try expectEqual(entries.count, 5, "all 5 valid entries parsed")
    try expectEqual(entries[0].line, snapUndated.text, "16:30 first")
    try expectEqual(entries[1].line, snapRepeating.text, "14:05 second")
    try expectEqual(entries[2].line, snapYesterday.text, "yesterday third")
    try expectEqual(entries[3].completedAt, nil, "unparsable 1 last")
    try expectEqual(entries[4].completedAt, nil, "unparsable 2 last")
    try expectEqual(entries[0].completedAt, completedTime2)

    // Same-minute tie-break: later in file (more recently completed) comes first
    let sameMinuteSecond = CompletedLog.entry(
        for: ReminderTSVLine(id: "second-same-min", due: "someday", title: "Second same minute"),
        completedAt: completedTime2
    )
    let textWithTie = CompletedLog.appending(sameMinuteSecond.text, to: text)
    let tieEntries = CompletedLog.entries(in: textWithTie)
    try expectEqual(tieEntries[0].tsv.id, "second-same-min", "more recently appended same-minute entry comes first")
    try expectEqual(tieEntries[1].tsv.id, "plan-q1", "earlier same-minute entry comes second")

    // Removing missing exact line -> removed = false, text unchanged
    let miss = CompletedLog.removing(exactLine: "does-not-exist\tsomeday\tNope", from: text)
    try expectEqual(miss.removed, false, "missing line returns removed=false")
    try expectEqual(miss.text, text, "missing removal preserves text")

    // Removing middle exact line
    let remMid = CompletedLog.removing(exactLine: snapRepeating.text, from: text)
    try expectEqual(remMid.removed, true, "existing line removed")
    try expectEqual(CompletedLog.splitLines(remMid.text).count, 4, "4 lines remain")
    try expect(!remMid.text.contains(snapRepeating.text), "removed line gone")

    // Removing only remaining line -> empty string
    let single = CompletedLog.appending(snapUndated.text, to: "")
    let remSingle = CompletedLog.removing(exactLine: snapUndated.text, from: single)
    try expectEqual(remSingle.removed, true)
    try expectEqual(remSingle.text, "", "removing last line returns empty string")
}

private func testCompletedLogRestoredLineAndCollision() throws {
    let completedAt = try makeDate("2026-12-28 14:05")
    let source = ReminderTSVLine(
        id: "standup-a1b2c3",
        due: "2026-12-28 09:30",
        title: "Send stand-up notes",
        notesField: "Notes line 1 ;; Notes line 2",
        meta: ReminderMeta(
            repeatRule: RepeatRule(unit: .day, every: 1),
            subtasks: [Subtask(id: "s1aaaa", title: "Collect", done: true)]
        )
    )
    let entry = CompletedLog.entry(for: source, completedAt: completedAt)

    // No collision -> keeps id, strips completedAt, keeps title/due/notes/subtasks
    let restoredNoCollision = CompletedLog.restoredLine(from: entry, existingIDs: ["other-1", "other-2"])
    guard let parsed1 = ReminderTSVLine(line: restoredNoCollision) else {
        throw TestFailure(message: "failed to parse restoredNoCollision")
    }
    try expectEqual(parsed1.id, "standup-a1b2c3", "id kept when no collision")
    try expectEqual(parsed1.due, "2026-12-28 09:30", "due kept")
    try expectEqual(parsed1.title, "Send stand-up notes", "title kept")
    try expectEqual(parsed1.notesField, "Notes line 1 ;; Notes line 2", "notes kept")
    try expectEqual(parsed1.meta.subtasks, source.meta.subtasks, "subtasks kept")
    try expectEqual(parsed1.meta.completedAt, nil, "completedAt stripped")
    try expectEqual(parsed1.meta.repeatRule, nil, "dropped repeat stays nil")

    // Collision (e.g. repeating series still in reminders.tsv with same id) -> generates new id from title
    let existing: Set<String> = ["standup-a1b2c3", "other-1"]
    let restoredCollision = CompletedLog.restoredLine(from: entry, existingIDs: existing)
    guard let parsed2 = ReminderTSVLine(line: restoredCollision) else {
        throw TestFailure(message: "failed to parse restoredCollision")
    }
    try expect(parsed2.id != "standup-a1b2c3", "new id generated on collision")
    try expect(!existing.contains(parsed2.id), "generated id not in existingIDs")
    try expect(parsed2.id.hasPrefix("send-stand-up-notes-"), "generated id slugged from title: \(parsed2.id)")
    try expectEqual(parsed2.due, "2026-12-28 09:30")
    try expectEqual(parsed2.title, "Send stand-up notes")
    try expectEqual(parsed2.notesField, "Notes line 1 ;; Notes line 2")
    try expectEqual(parsed2.meta.subtasks, source.meta.subtasks)
    try expectEqual(parsed2.meta.completedAt, nil)
}

private func testCompletedLogMergingUnion() throws {
    let l1 = "a-1\t2026-12-27 09:00\tFirst\t\t{\"completedAt\":\"2026-12-27 09:10\"}"
    let l2 = "b-2\t2026-12-27 10:00\tSecond\t\t{\"completedAt\":\"2026-12-27 10:05\"}"
    let l3 = "a-1\t2026-12-28 09:00\tFirst\t\t{\"completedAt\":\"2026-12-28 09:12\"}" // same id, different occurrence -> KEPT!
    let l4 = "c-3\tsomeday\tThird\t\t{\"completedAt\":\"2026-12-28 11:00\"}"

    let folder = [l1, l2, l1].joined(separator: "\n") + "\n"
    let device = [l2, l3, l4].joined(separator: "\n") + "\n"

    let merged = CompletedLog.merging(folder: folder, device: device)
    let lines = CompletedLog.splitLines(merged)
    try expectEqual(lines, [l1, l2, l3, l4], "union drops exact duplicates, keeps distinct occurrences with same id")

    // Empty cases
    try expectEqual(CompletedLog.merging(folder: "", device: ""), "", "both empty -> empty")
    try expectEqual(CompletedLog.merging(folder: "", device: l4 + "\n"), l4 + "\n", "folder empty -> device")
    try expectEqual(CompletedLog.merging(folder: l1 + "\n", device: ""), l1 + "\n", "device empty -> folder")
}

private func testCompletedFormatting() throws {
    let now = try makeDate("2026-12-28 18:00") // Monday Dec 28, 2026
    let today = try makeDate("2026-12-28 14:05")
    let yesterday = try makeDate("2026-12-27 11:20")
    let older = try makeDate("2026-12-24 09:00")

    try expectEqual(Format.completedDayTitle(today, relativeTo: now), "Today")
    try expectEqual(Format.completedDayTitle(yesterday, relativeTo: now), "Yesterday")
    try expectEqual(Format.completedDayTitle(older, relativeTo: now), "Thursday, Dec 24")
    try expectEqual(Format.completedDayTitle(nil, relativeTo: now), "Earlier")

    let datedSnap = CompletedLog.entry(
        for: ReminderTSVLine(id: "d1", due: "2026-12-28 09:00", title: "Dated"),
        completedAt: today
    )
    let datedEntry = CompletedEntry(line: datedSnap.text, tsv: datedSnap, completedAt: today)
    try expectEqual(
        Format.completedCaption(for: datedEntry, relativeTo: now),
        "Completed 14:05 · was due Mon 09:00",
        "dated caption"
    )

    let undatedSnap = CompletedLog.entry(
        for: ReminderTSVLine(id: "u1", due: "someday", title: "Undated"),
        completedAt: today
    )
    let undatedEntry = CompletedEntry(line: undatedSnap.text, tsv: undatedSnap, completedAt: today)
    try expectEqual(
        Format.completedCaption(for: undatedEntry, relativeTo: now),
        "Completed 14:05",
        "undated caption omits was due"
    )
}

// MARK: - Swipe gesture logic tests

private func testSwipeOutcomeThresholdsAndFling() throws {
    let width = 400.0

    // Distance threshold = 40 % (160 pt of 400 pt)
    try expectEqual(swipeOutcome(translation: 159.9, velocity: 0, width: width, action: .markDone), .cancel, "just below 40% right")
    try expectEqual(swipeOutcome(translation: 160.0, velocity: 0, width: width, action: .markDone), .commit, "exact 40% right")
    try expectEqual(swipeOutcome(translation: 220.0, velocity: 0, width: width, action: .edit), .commit, "past 40% right")
    try expectEqual(swipeOutcome(translation: -159.9, velocity: 0, width: width, action: .delete), .cancel, "just below 40% left")
    try expectEqual(swipeOutcome(translation: -160.0, velocity: 0, width: width, action: .delete), .commit, "exact 40% left")
    try expectEqual(swipeOutcome(translation: -250.0, velocity: 0, width: width, action: .delete), .commit, "past 40% left")

    // Fast fling > 800 pt/s in the swipe direction commits even below 40%
    try expectEqual(swipeOutcome(translation: 40, velocity: 800, width: width, action: .markDone), .cancel, "exact 800 velocity does not fling-commit")
    try expectEqual(swipeOutcome(translation: 40, velocity: 801, width: width, action: .markDone), .commit, "right fling > 800 commits")
    try expectEqual(swipeOutcome(translation: -40, velocity: -800, width: width, action: .delete), .cancel, "exact -800 velocity does not fling-commit")
    try expectEqual(swipeOutcome(translation: -40, velocity: -801, width: width, action: .delete), .commit, "left fling < -800 commits")

    // Fast fling in the opposite direction cancels
    try expectEqual(swipeOutcome(translation: 80, velocity: -950, width: width, action: .markDone), .cancel, "opposing fling below threshold cancels")
    try expectEqual(swipeOutcome(translation: 180, velocity: -950, width: width, action: .markDone), .cancel, "opposing fling past threshold cancels")
    try expectEqual(swipeOutcome(translation: -180, velocity: 950, width: width, action: .delete), .cancel, "opposing right fling on left swipe cancels")

    // Moderate opposite drift past 40% still commits
    try expectEqual(swipeOutcome(translation: 180, velocity: -200, width: width, action: .markDone), .commit, "slow drift past 40% still commits")

    // .none NEVER commits regardless of distance or fling velocity
    try expectEqual(swipeOutcome(translation: 300, velocity: 0, width: width, action: .none), .cancel, "none never commits on distance")
    try expectEqual(swipeOutcome(translation: 300, velocity: 1500, width: width, action: .none), .cancel, "none never commits on fling")
    try expectEqual(swipeOutcome(translation: -300, velocity: -1500, width: width, action: .none), .cancel, "none never commits left")

    // Edge cases: zero translation or non-positive width
    try expectEqual(swipeOutcome(translation: 0, velocity: 1200, width: width, action: .markDone), .cancel, "zero translation cancels")
    try expectEqual(swipeOutcome(translation: 200, velocity: 0, width: 0, action: .markDone), .cancel, "zero width cancels")
    try expectEqual(swipeOutcome(translation: 200, velocity: 0, width: -100, action: .markDone), .cancel, "negative width cancels")
}

private func testShouldBeginHorizontalSwipePredicate() throws {
    // Strictly |vx| > 1.5 * |vy|
    try expect(shouldBeginHorizontalSwipe(vx: 100, vy: 0), "pure right")
    try expect(shouldBeginHorizontalSwipe(vx: -100, vy: 0), "pure left")
    try expect(shouldBeginHorizontalSwipe(vx: 151, vy: 100), "just above 1.5x ratio")
    try expect(shouldBeginHorizontalSwipe(vx: -151, vy: -100), "negative just above 1.5x ratio")
    try expect(shouldBeginHorizontalSwipe(vx: 151, vy: -100), "mixed signs above 1.5x ratio")

    try expect(!shouldBeginHorizontalSwipe(vx: 150, vy: 100), "exact 1.5x ratio returns false")
    try expect(!shouldBeginHorizontalSwipe(vx: -150, vy: 100), "negative exact 1.5x ratio returns false")
    try expect(!shouldBeginHorizontalSwipe(vx: 100, vy: 100), "45 degree diagonal returns false")
    try expect(!shouldBeginHorizontalSwipe(vx: 0, vy: 200), "pure vertical returns false")
    try expect(!shouldBeginHorizontalSwipe(vx: 0, vy: 0), "zero velocity returns false")
    try expect(!shouldBeginHorizontalSwipe(vx: .nan, vy: 0), "NaN returns false")
    try expect(!shouldBeginHorizontalSwipe(vx: .infinity, vy: 0), "infinity returns false")
}

private func testSwipeVisualOffsetAndDemoSpec() throws {
    let width = 400.0
    // 1:1 tracking up to 60% (240 pt)
    try expectEqual(swipeVisualOffset(rawTranslation: 100, width: width, action: .markDone), 100, "1:1 within 60% right")
    try expectEqual(swipeVisualOffset(rawTranslation: -240, width: width, action: .delete), -240, "1:1 at exact 60% left")

    // Rubber-banding beyond 60%
    let pastRight = swipeVisualOffset(rawTranslation: 340, width: width, action: .markDone)
    try expect(pastRight > 240 && pastRight < 340, "rubber-banded right offset \(pastRight) between 240 and 340")
    let pastLeft = swipeVisualOffset(rawTranslation: -340, width: width, action: .delete)
    try expect(pastLeft < -240 && pastLeft > -340, "rubber-banded left offset \(pastLeft) between -340 and -240")

    // .none light resistance capped strictly below 12 pt
    let noneSmall = swipeVisualOffset(rawTranslation: 20, width: width, action: .none)
    let noneHuge = swipeVisualOffset(rawTranslation: 1000, width: width, action: .none)
    let noneLeft = swipeVisualOffset(rawTranslation: -1000, width: width, action: .none)
    try expect(noneSmall > 0 && noneSmall < 12, "none small offset resisted")
    try expect(noneHuge > noneSmall && noneHuge <= 12, "none huge offset capped at 12: \(noneHuge)")
    try expect(noneLeft < 0 && noneLeft >= -12, "none left offset capped at -12: \(noneLeft)")

    // SwipeDemoSpec parsing
    let demoLeft = SwipeDemoSpec.parse("standup-notes-a1b2c3:left:0.35")
    try expectEqual(demoLeft, SwipeDemoSpec(reminderID: "standup-notes-a1b2c3", direction: .left, fraction: 0.35), "parse left demo")
    let demoRight = SwipeDemoSpec.parse("standup-notes-a1b2c3:RIGHT:0.5")
    try expectEqual(demoRight, SwipeDemoSpec(reminderID: "standup-notes-a1b2c3", direction: .right, fraction: 0.5), "parse right demo case-insensitive")
    let demoClamp = SwipeDemoSpec.parse("id-1:left:1.5")
    try expectEqual(demoClamp, SwipeDemoSpec(reminderID: "id-1", direction: .left, fraction: 1.0), "clamp > 1")
    try expectEqual(SwipeDemoSpec.parse("bad-spec"), nil, "invalid spec returns nil")
    try expectEqual(SwipeDemoSpec.parse(":left:0.5"), nil, "empty id returns nil")
    try expectEqual(SwipeDemoSpec.parse("id:up:0.5"), nil, "invalid direction returns nil")
}

private func testSyncProviderDetect() throws {
    let macHome = "/Users/alice"

    // macOS standard paths
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/Library/Mobile Documents/com~apple~CloudDocs/Reminders", home: macHome),
        .iCloud,
        "Mac iCloud Drive subfolder"
    )
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/Library/Mobile Documents/com~apple~CloudDocs/", home: macHome),
        .iCloud,
        "Mac iCloud Drive root with trailing slash"
    )
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/Library/CloudStorage/OneDrive-Personal/Work Reminders", home: macHome),
        .oneDrive,
        "Mac OneDrive personal"
    )
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/Library/CloudStorage/OneDrive-AcmeCorp/Reminders", home: macHome),
        .oneDrive,
        "Mac OneDrive work"
    )
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/Library/CloudStorage/GoogleDrive-alice@gmail.com/My Drive/Reminders", home: macHome),
        .googleDrive,
        "Mac Google Drive"
    )
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/Library/CloudStorage/Dropbox/Reminders", home: macHome),
        .dropbox,
        "Mac CloudStorage Dropbox"
    )
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/Library/CloudStorage/Dropbox-Work/Reminders", home: macHome),
        .dropbox,
        "Mac CloudStorage Dropbox-Work"
    )
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/Dropbox/Reminders", home: macHome),
        .dropbox,
        "Mac legacy ~/Dropbox"
    )
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/Dropbox", home: macHome),
        .dropbox,
        "Mac legacy ~/Dropbox root"
    )

    // macOS non-cloud / false-positive guards
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/DropboxBackup/Reminders", home: macHome),
        .local,
        "DropboxBackup is not Dropbox"
    )
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/Documents/OneDrive-notes", home: macHome),
        .local,
        "plain Documents folder mentioning OneDrive is local"
    )
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/Library/CloudStorage/Box-Box/OneDrive-subfolder", home: macHome),
        .local,
        "unknown CloudStorage mount does not match nested subfolder name"
    )
    try expectEqual(
        SyncProvider.detect(path: "/Users/alice/.config/work-reminders", home: macHome),
        .local,
        "default hidden local dir"
    )
    try expectEqual(
        SyncProvider.detect(path: "/tmp/work-reminders", home: macHome),
        .local,
        "tmp dir"
    )
    try expectEqual(
        SyncProvider.detect(path: "", home: macHome),
        .local,
        "empty path"
    )

    // iOS paths (with iOS app sandbox home)
    let iosHome = "/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555"
    try expectEqual(
        SyncProvider.detect(path: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/Reminders", home: iosHome),
        .iCloud,
        "iOS iCloud Drive /private/var/mobile"
    )
    try expectEqual(
        SyncProvider.detect(path: "/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/Reminders", home: iosHome),
        .iCloud,
        "iOS iCloud Drive /var/mobile"
    )
    try expectEqual(
        SyncProvider.detect(
            path: "/private/var/mobile/Containers/Shared/AppGroup/AAAA-BBBB/File Provider Storage/com.microsoft.skydrive.OneDriveFileProvider/Reminders",
            home: iosHome
        ),
        .oneDrive,
        "iOS File Provider OneDrive"
    )
    try expectEqual(
        SyncProvider.detect(
            path: "/private/var/mobile/Containers/Shared/AppGroup/AAAA-BBBB/File Provider Storage/com.google.Drive.FileProviderExtension/My Drive/Reminders",
            home: iosHome
        ),
        .googleDrive,
        "iOS File Provider Google Drive"
    )
    try expectEqual(
        SyncProvider.detect(
            path: "/private/var/mobile/Containers/Shared/AppGroup/AAAA-BBBB/File Provider Storage/Google Drive/Reminders",
            home: iosHome
        ),
        .googleDrive,
        "iOS File Provider Google Drive spaced"
    )
    try expectEqual(
        SyncProvider.detect(
            path: "/private/var/mobile/Containers/Shared/AppGroup/AAAA-BBBB/File Provider Storage/Dropbox/Reminders",
            home: iosHome
        ),
        .dropbox,
        "iOS File Provider Dropbox"
    )
    try expectEqual(
        SyncProvider.detect(
            path: "/private/var/mobile/Containers/Shared/AppGroup/AAAA-BBBB/File Provider Storage/com.apple.CloudDocs/Reminders",
            home: iosHome
        ),
        .iCloud,
        "iOS File Provider CloudDocs"
    )
    try expectEqual(
        SyncProvider.detect(
            path: "/private/var/mobile/Containers/Shared/AppGroup/AAAA-BBBB/File Provider Storage/Nextcloud/Reminders",
            home: iosHome
        ),
        .local,
        "iOS File Provider unknown provider falls back to local"
    )
    try expectEqual(
        SyncProvider.detect(
            path: "/var/mobile/Containers/Data/Application/11111111/Library/Application Support/Reminders",
            home: iosHome
        ),
        .local,
        "iOS app local storage"
    )

    // Display names and wording properties
    try expectEqual(SyncProvider.iCloud.macDisplayName, "iCloud Drive")
    try expectEqual(SyncProvider.oneDrive.macDisplayName, "OneDrive")
    try expectEqual(SyncProvider.googleDrive.macDisplayName, "Google Drive")
    try expectEqual(SyncProvider.dropbox.macDisplayName, "Dropbox")
    try expectEqual(SyncProvider.local.macDisplayName, "On this Mac")

    try expectEqual(SyncProvider.iCloud.iosDisplayName, "iCloud Drive")
    try expectEqual(SyncProvider.oneDrive.iosDisplayName, "OneDrive")
    try expectEqual(SyncProvider.googleDrive.iosDisplayName, "Google Drive")
    try expectEqual(SyncProvider.dropbox.iosDisplayName, "Dropbox")
    try expectEqual(SyncProvider.local.iosDisplayName, "Folder")

    try expectEqual(SyncProvider.iCloud.cloudStatusName, "iCloud")
    try expectEqual(SyncProvider.oneDrive.cloudStatusName, "OneDrive")
    try expectEqual(SyncProvider.googleDrive.cloudStatusName, "Google Drive")
    try expectEqual(SyncProvider.dropbox.cloudStatusName, "Dropbox")
    try expectEqual(SyncProvider.local.cloudStatusName, "the cloud")
}

// MARK: - WeekendDays tests

private func testWeekendDaysHelpers() throws {
    var usCal = Calendar(identifier: .gregorian)
    usCal.locale = Locale(identifier: "en_US")
    try expectEqual(WeekendDays.systemDefault(calendar: usCal), [6, 7], "en_US weekend is Sat+Sun")
    try expectEqual(WeekendDays.orderedWeekdays(calendar: usCal), [7, 1, 2, 3, 4, 5, 6], "en_US starts on Sun")
    try expectEqual(WeekendDays.skipsCaption(for: [6, 7], calendar: usCal), "Skips Sat & Sun")
    try expectEqual(WeekendDays.skipsCaption(for: [5], calendar: usCal), "Skips Fri")
    try expectEqual(WeekendDays.skipsCaption(for: [4, 5, 6], calendar: usCal), "Skips Thu, Fri & Sat")

    var faCal = Calendar(identifier: .gregorian)
    faCal.locale = Locale(identifier: "fa_IR")
    try expectEqual(WeekendDays.systemDefault(calendar: faCal), [5], "fa_IR weekend is Fri")
    try expectEqual(WeekendDays.orderedWeekdays(calendar: faCal), [6, 7, 1, 2, 3, 4, 5], "fa_IR starts on Sat")

    // Toggling enforces 1...6 invariant
    try expectEqual(WeekendDays.toggling(5, in: [5]), [5], "cannot deselect last remaining day")
    try expectEqual(WeekendDays.toggling(6, in: [5]), [5, 6], "adds second day sorted")
    try expectEqual(WeekendDays.toggling(7, in: [1, 2, 3, 4, 5, 6]), [1, 2, 3, 4, 5, 6], "cannot select all 7 days")
    try expectEqual(WeekendDays.toggling(6, in: [1, 2, 3, 4, 5, 6]), [1, 2, 3, 4, 5], "removes 6th day")

    // RepeatRule.skipsCaption
    try expectEqual(RepeatRule(unit: .day, every: 1).skipsCaption(calendar: usCal), nil)
    try expectEqual(RepeatRule(unit: .weekday, every: 1).skipsCaption(calendar: usCal), "Skips Sat & Sun")
    try expectEqual(RepeatRule(unit: .weekday, every: 1, weekend: [5]).skipsCaption(calendar: usCal), "Skips Fri")

    // loadOrInitialize stores once, then honors edits
    let suiteName = "wr-weekend-test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let initial = WeekendDays.loadOrInitialize(from: defaults, key: "settings.weekendDays", calendar: faCal)
    try expectEqual(initial, [5], "first launch stores region weekend")
    // Subsequent launch with a different calendar still reads stored value
    let persisted = WeekendDays.loadOrInitialize(from: defaults, key: "settings.weekendDays", calendar: usCal)
    try expectEqual(persisted, [5], "stored weekend is not overwritten on subsequent launch")
}

// MARK: - Runner

@main
struct CoreTestsMain {
    static func main() {
        let tests: [(String, () throws -> Void)] = [
            ("parseFieldCountsAndInvalidLines", testParseFieldCountsAndInvalidLines),
            ("parseCRLFLines", testParseCRLFLines),
            ("parseDetailsAndCodeDetection", testParseDetailsAndCodeDetection),
            ("sortingByDueDate", testSortingByDueDate),
            ("isDueParseableAndUnparsable", testIsDueParseableAndUnparsable),
            ("scheduleStrings", testScheduleStrings),
            ("sectionsGrouping", testSectionsGrouping),
            ("removeReminderMiddleFirstLastAndMissing", testRemoveReminderMiddleFirstLastAndMissing),
            ("reinsertOriginalIndexClampedAndNoDuplicate", testReinsertOriginalIndexClampedAndNoDuplicate),
            ("agendaSummaryAndCodeCommands", testAgendaSummaryAndCodeCommands),
            ("sanitizeField", testSanitizeField),
            ("makeIDSluggingCapAndCollisionRetry", testMakeIDSluggingCapAndCollisionRetry),
            ("makeLineAndRoundTrip", testMakeLineAndRoundTrip),
            ("notesDetailsRoundTrip", testNotesDetailsRoundTrip),
            ("appendAndReplaceReminder", testAppendAndReplaceReminder),
            ("mergeReminderTexts", testMergeReminderTexts),
            ("sameReminders", testSameReminders),
            ("waitForCurrentCopyImmediatelyCurrent", testWaitForCurrentCopyImmediatelyCurrent),
            ("waitForCurrentCopyNotUbiquitous", testWaitForCurrentCopyNotUbiquitous),
            ("waitForCurrentCopyBecomesCurrentAfterThreeSleeps", testWaitForCurrentCopyBecomesCurrentAfterThreeSleeps),
            ("waitForCurrentCopyTimesOut", testWaitForCurrentCopyTimesOut),
            ("waitForCurrentCopyFailsAfterNotCurrent", testWaitForCurrentCopyFailsAfterNotCurrent),
            ("syncedTimestampFormatting", testSyncedTimestampFormatting),
            ("cloudSyncFooterNotCloudAndUpdated", testCloudSyncFooterNotCloudAndUpdated),
            ("cloudSyncFooterThirtySecondBoundary", testCloudSyncFooterThirtySecondBoundary),
            ("cloudSyncFooterPriorities", testCloudSyncFooterPriorities),
            ("notesCodec", testNotesCodec),
            ("reminderMetaEncodeDecodeAndSubtaskID", testReminderMetaEncodeDecodeAndSubtaskID),
            ("reminderTSVLine", testReminderTSVLine),
            ("repeatRuleNextDueAndShortLabel", testRepeatRuleNextDueAndShortLabel),
            ("advancedForCompletionAndTogglingSubtask", testAdvancedForCompletionAndTogglingSubtask),
            ("mdParserConstructsAndCodeCommands", testMDParserConstructsAndCodeCommands),
            ("reminderLineMetaRoundTripAndMergeDiff", testReminderLineMetaRoundTripAndMergeDiff),
            ("toneSynthWavData", testToneSynthWavData),
            ("alertProfileSignaturesAndSoundMapping", testAlertProfileSignaturesAndSoundMapping),
            ("deterministicAlarmUUID", testDeterministicAlarmUUID),
            ("markdownEditingWrapAndCursor", testMarkdownEditingWrapAndCursor),
            ("markdownEditingLinePrefixes", testMarkdownEditingLinePrefixes),
            ("markdownEditingCodeBlockAndLink", testMarkdownEditingCodeBlockAndLink),
            ("settingSubtask", testSettingSubtask),
            ("freshLineTransformPreservesConcurrentEdits", testFreshLineTransformPreservesConcurrentEdits),
            ("completedMetaRoundTripAndActiveIsolation", testCompletedMetaRoundTripAndActiveIsolation),
            ("completedLogEntryAppendRemoveAndSort", testCompletedLogEntryAppendRemoveAndSort),
            ("completedLogRestoredLineAndCollision", testCompletedLogRestoredLineAndCollision),
            ("completedLogMergingUnion", testCompletedLogMergingUnion),
            ("completedFormatting", testCompletedFormatting),
            ("swipeOutcomeThresholdsAndFling", testSwipeOutcomeThresholdsAndFling),
            ("shouldBeginHorizontalSwipePredicate", testShouldBeginHorizontalSwipePredicate),
            ("swipeVisualOffsetAndDemoSpec", testSwipeVisualOffsetAndDemoSpec),
            ("syncProviderDetect", testSyncProviderDetect),
            ("weekendDaysHelpers", testWeekendDaysHelpers),
        ]

        var failures = 0
        for (name, test) in tests {
            do {
                try test()
                print("PASS \(name)")
            } catch let failure as TestFailure {
                failures += 1
                print("FAIL \(name): \(failure.message)")
            } catch {
                failures += 1
                print("FAIL \(name): \(error)")
            }
        }

        let fixtureSummary = FixtureRunner.runAll()
        failures += fixtureSummary.failures

        if failures == 0 {
            print("all \(tests.count) tests and \(fixtureSummary.totalCases) fixture cases passed")
            exit(0)
        } else {
            print("\(failures) failures across \(tests.count) tests and \(fixtureSummary.totalCases) fixture cases")
            exit(1)
        }
    }
}
