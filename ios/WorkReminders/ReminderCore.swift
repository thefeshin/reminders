import Foundation

// MARK: - Data

enum DetailPart: Equatable, Sendable {
    case text(String)
    case code(String)
}

enum DetailRun: Equatable, Sendable {
    case text([String])
    case code(String)
}

struct Reminder: Identifiable, Equatable, Sendable {
    let id: String
    let dueRaw: String
    let dueDate: Date?
    let title: String
    let details: [DetailPart]
    let notes: String
    let meta: ReminderMeta
    let extraColumns: [String]

    init(
        id: String,
        dueRaw: String,
        dueDate: Date?,
        title: String,
        details: [DetailPart],
        notes: String? = nil,
        meta: ReminderMeta = .empty,
        extraColumns: [String] = []
    ) {
        self.id = id
        self.dueRaw = dueRaw
        self.dueDate = dueDate
        self.title = title
        self.details = details
        self.notes = notes ?? ReminderLine.notesText(from: details)
        self.meta = meta
        self.extraColumns = extraColumns
    }

    var repeatRule: RepeatRule? {
        meta.repeatRule
    }

    var subtasks: [Subtask] {
        meta.subtasks
    }

    var hasDetails: Bool {
        !notes.isEmpty || !subtasks.isEmpty
    }

    var codeCommands: [String] {
        MDParser.codeCommands(in: MDParser.parse(notes))
    }

    func isDue(at now: Date, nowRaw: String) -> Bool {
        guard let dueDate else { return false }
        // Due timestamps carry minute precision (seconds == 0), so
        // dueDate <= now is true iff the due minute is at or before now.
        return dueDate <= now
    }

    func isWithin24Hours(at now: Date, nowRaw: String) -> Bool {
        guard !isDue(at: now, nowRaw: nowRaw), let dueDate else { return false }
        return dueDate.timeIntervalSince(now) < 24 * 3600
    }

    // Group consecutive text paragraphs so they render in a single stack with
    // consistent paragraph spacing between code blocks.
    var detailRuns: [DetailRun] {
        var runs: [DetailRun] = []
        for part in details {
            switch part {
            case .text(let paragraph):
                if case .text(var existing) = runs.last {
                    existing.append(paragraph)
                    runs[runs.count - 1] = .text(existing)
                } else {
                    runs.append(.text([paragraph]))
                }
            case .code(let command):
                runs.append(.code(command))
            }
        }
        return runs
    }
}

struct ReminderSection: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let isDue: Bool
    var reminders: [Reminder]

    static func group(_ reminders: [Reminder], now: Date) -> [ReminderSection] {
        let raw = Format.rawMinute(now)
        var due: [Reminder] = []
        var dated: [(Reminder, Date)] = []
        var unparsable: [Reminder] = []

        for reminder in reminders {
            if reminder.isDue(at: now, nowRaw: raw) {
                due.append(reminder)
            } else if let date = reminder.dueDate {
                dated.append((reminder, date))
            } else {
                unparsable.append(reminder)
            }
        }

        var result: [ReminderSection] = []
        if !due.isEmpty {
            result.append(ReminderSection(id: "due", title: "Due", isDue: true, reminders: due))
        }

        dated.sort { $0.1 < $1.1 }
        for (reminder, date) in dated {
            let days = Format.calendarDayDiff(from: now, to: date)
            let id: String
            let title: String
            if days == 0 {
                id = "today"
                title = "Today"
            } else if days == 1 {
                id = "tomorrow"
                title = "Tomorrow"
            } else {
                id = "day-\(Format.isoDay(date))"
                title = Format.sectionDay(date, relativeTo: now)
            }
            if result.last?.id == id {
                result[result.count - 1].reminders.append(reminder)
            } else {
                result.append(ReminderSection(id: id, title: title, isDue: false, reminders: [reminder]))
            }
        }

        if !unparsable.isEmpty {
            result.append(ReminderSection(id: "later", title: "Later", isDue: false, reminders: unparsable))
        }
        return result
    }
}

// MARK: - Parser

enum ReminderParser {
    static func parseReminders(from text: String) -> [Reminder] {
        var result: [Reminder] = []
        for line in splitLines(text) {
            guard let tsv = ReminderTSVLine(line: line) else { continue }
            let parts = parseDetails(tsv.notesField)
            result.append(Reminder(
                id: tsv.id,
                dueRaw: tsv.due,
                dueDate: Format.parseDue(tsv.due),
                title: tsv.title,
                details: parts,
                notes: tsv.notes,
                meta: tsv.meta,
                extraColumns: tsv.extraColumns
            ))
        }
        return result.sorted { lhs, rhs in
            switch (lhs.dueDate, rhs.dueDate) {
            case let (l?, r?): return l < r
            default: return lhs.dueRaw < rhs.dueRaw
            }
        }
    }

    // Legacy: not part of the shared format
    static func parseDetails(_ raw: String) -> [DetailPart] {
        guard !raw.isEmpty else { return [] }
        return raw.components(separatedBy: " ;; ").compactMap { chunk in
            guard !chunk.isEmpty else { return nil }
            if chunk.count >= 2, chunk.hasPrefix("`"), chunk.hasSuffix("`") {
                return .code(String(chunk.dropFirst().dropLast()))
            }
            return .text(chunk)
        }
    }

    static func splitLines(_ text: String) -> [String] {
        ReminderTSVLine.splitLines(text)
    }

    static func firstField(of line: String) -> String {
        line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? ""
    }
}

// MARK: - Line Building

enum ReminderLine {
    static let undatedDue = "someday"

    private static let idAlphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")

    static func defaultRandomSuffix() -> String {
        var rng = SystemRandomNumberGenerator()
        return String((0..<6).map { _ in idAlphabet.randomElement(using: &rng)! })
    }

    static func sanitizeField(_ s: String) -> String {
        s.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func makeID(
        title: String,
        existingIDs: Set<String>,
        randomSuffix: () -> String = defaultRandomSuffix
    ) -> String {
        var slug = ""
        var lastWasHyphen = false
        for ch in title.lowercased() {
            if let ascii = ch.asciiValue,
               (ascii >= 97 && ascii <= 122) || (ascii >= 48 && ascii <= 57) {
                slug.append(ch)
                lastWasHyphen = false
            } else if !lastWasHyphen {
                slug.append("-")
                lastWasHyphen = true
            }
        }
        while slug.first == "-" { slug.removeFirst() }
        while slug.last == "-" { slug.removeLast() }
        if slug.count > 32 {
            slug = String(slug.prefix(32))
            while slug.last == "-" { slug.removeLast() }
        }
        if slug.isEmpty {
            slug = "reminder"
        }

        while true {
            let candidate = "\(slug)-\(randomSuffix())"
            if !existingIDs.contains(candidate) {
                return candidate
            }
        }
    }

    static func dueField(for date: Date?) -> String {
        if let date {
            return Format.rawMinute(date)
        }
        return undatedDue
    }

    static func detailsField(fromNotes notes: String) -> String {
        NotesCodec.field(fromNotes: notes)
    }

    static func notesText(from details: [DetailPart]) -> String {
        details.map { part in
            switch part {
            case .text(let s):
                return s
            case .code(let c):
                return "`\(c)`"
            }
        }.joined(separator: "\n")
    }

    static func make(
        id: String,
        dueRaw: String,
        title: String,
        notes: String,
        meta: ReminderMeta,
        extraColumns: [String] = []
    ) -> String {
        let cleanID = sanitizeField(id)
        let cleanDue = sanitizeField(dueRaw)
        let dueStr = cleanDue.isEmpty ? undatedDue : cleanDue
        let cleanTitle = sanitizeField(title)
        let detailsStr = detailsField(fromNotes: notes)
        var activeMeta = meta
        activeMeta.completedAt = nil
        return ReminderTSVLine(
            id: cleanID,
            due: dueStr,
            title: cleanTitle,
            notesField: detailsStr,
            meta: activeMeta,
            extraColumns: extraColumns
        ).text
    }

    static func make(
        id: String,
        due: Date?,
        title: String,
        notes: String,
        meta: ReminderMeta,
        extraColumns: [String] = []
    ) -> String {
        make(id: id, dueRaw: dueField(for: due), title: title, notes: notes, meta: meta, extraColumns: extraColumns)
    }
}

// MARK: - Text Edit Helpers

func removeReminder(id: String, from text: String) -> (text: String, removedLine: String, index: Int)? {
    var lines = ReminderParser.splitLines(text)
    guard let index = lines.firstIndex(where: { ReminderParser.firstField(of: $0) == id }) else {
        return nil
    }
    let removedLine = lines.remove(at: index)
    let output = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    return (text: output, removedLine: removedLine, index: index)
}

func reinsert(line: String, at index: Int, into text: String) -> String {
    var lines = ReminderParser.splitLines(text)
    let id = ReminderParser.firstField(of: line)
    if !id.isEmpty, lines.contains(where: { ReminderParser.firstField(of: $0) == id }) {
        return text
    }
    let clampedIndex = min(max(0, index), lines.count)
    lines.insert(line, at: clampedIndex)
    return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
}

func appendReminder(line: String, to text: String) -> String {
    var lines = ReminderParser.splitLines(text)
    lines.append(line)
    return lines.joined(separator: "\n") + "\n"
}

func replaceReminder(id: String, with line: String, in text: String) -> String? {
    var lines = ReminderParser.splitLines(text)
    guard let index = lines.firstIndex(where: { ReminderParser.firstField(of: $0) == id }) else {
        return nil
    }
    lines[index] = line
    return lines.joined(separator: "\n") + "\n"
}

func mutateReminderLine(
    id: String,
    in text: String,
    transform: (ReminderTSVLine) -> ReminderTSVLine?
) -> (text: String, oldLine: String, newLine: String)? {
    var lines = ReminderParser.splitLines(text)
    guard let index = lines.firstIndex(where: { ReminderParser.firstField(of: $0) == id }),
          let parsed = ReminderTSVLine(line: lines[index]),
          let updated = transform(parsed) else {
        return nil
    }
    let oldLine = lines[index]
    let newLine = updated.text
    lines[index] = newLine
    return (text: lines.joined(separator: "\n") + "\n", oldLine: oldLine, newLine: newLine)
}

private struct ReminderContentKey: Hashable {
    let due: String
    let title: String
    let details: String
    let meta: String
    let extraColumns: [String]
}

private struct CanonicalReminderKey: Hashable {
    let id: String
    let due: String
    let title: String
    let details: String
    let meta: String
    let extraColumns: [String]
}

func mergeReminderTexts(folder: String, device: String) -> (text: String, addedFromDevice: Int) {
    var resultLines = ReminderParser.splitLines(folder)
    var existingIDs = Set<String>()
    var existingContents = Set<ReminderContentKey>()

    for line in resultLines {
        let first = ReminderParser.firstField(of: line)
        if !first.isEmpty {
            existingIDs.insert(first)
        }
        if let tsv = ReminderTSVLine(line: line) {
            existingContents.insert(ReminderContentKey(
                due: tsv.due,
                title: tsv.title,
                details: tsv.notesField,
                meta: tsv.meta.encodedField,
                extraColumns: tsv.extraColumns
            ))
        }
    }

    var addedFromDevice = 0
    for line in ReminderParser.splitLines(device) {
        guard let tsv = ReminderTSVLine(line: line) else { continue }
        let contentKey = ReminderContentKey(
            due: tsv.due,
            title: tsv.title,
            details: tsv.notesField,
            meta: tsv.meta.encodedField,
            extraColumns: tsv.extraColumns
        )
        if existingIDs.contains(tsv.id) || existingContents.contains(contentKey) {
            continue
        }
        resultLines.append(line)
        existingIDs.insert(tsv.id)
        existingContents.insert(contentKey)
        addedFromDevice += 1
    }

    let output = resultLines.isEmpty ? "" : resultLines.joined(separator: "\n") + "\n"
    return (text: output, addedFromDevice: addedFromDevice)
}

private func canonicalReminderSet(in text: String) -> Set<CanonicalReminderKey> {
    var set = Set<CanonicalReminderKey>()
    for line in ReminderParser.splitLines(text) {
        guard let tsv = ReminderTSVLine(line: line) else { continue }
        set.insert(CanonicalReminderKey(
            id: tsv.id,
            due: tsv.due,
            title: tsv.title,
            details: tsv.notesField,
            meta: tsv.meta.encodedField,
            extraColumns: tsv.extraColumns
        ))
    }
    return set
}

func sameReminders(_ a: String, _ b: String) -> Bool {
    canonicalReminderSet(in: a) == canonicalReminderSet(in: b)
}

// MARK: - Formatting

enum Format {
    private static let lock = NSLock()

    private static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = pattern
        return f
    }

    private static let dueParser = formatter("yyyy-MM-dd HH:mm")
    private static let clock24 = formatter("HH:mm")
    private static let headerDay = formatter("EEEE, MMMM d")
    private static let weekdayOnly = formatter("EEEE")
    private static let monthDayOnly = formatter("MMMM d")
    private static let shortWeekdayClock = formatter("EEE HH:mm")
    private static let shortMonthDay = formatter("MMM d")
    private static let shortMonthDayClock = formatter("MMM d, HH:mm")
    private static let shortMonthDayWithYear = formatter("MMM d, yyyy")
    private static let shortMonthDayWithYearClock = formatter("MMM d, yyyy HH:mm")
    private static let sectionDaySameYear = formatter("EEEE, MMM d")
    private static let sectionDayWithYear = formatter("EEEE, MMM d, yyyy")
    private static let isoDayFormatter = formatter("yyyy-MM-dd")

    private static func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    static func parseDue(_ raw: String) -> Date? {
        ReminderTSVLine.parseDue(raw)
    }

    static func rawMinute(_ date: Date) -> String {
        ReminderTSVLine.formatDue(date)
    }

    static func headerDate(_ date: Date) -> String {
        withLock { headerDay.string(from: date) }
    }

    static func compactHeaderDate(_ date: Date) -> String {
        withLock { sectionDaySameYear.string(from: date) }
    }

    static func agendaSummary(for sections: [ReminderSection]) -> String {
        var dueCount = 0
        var upcomingCount = 0
        for section in sections {
            if section.isDue {
                dueCount += section.reminders.count
            } else {
                upcomingCount += section.reminders.count
            }
        }
        return agendaSummary(due: dueCount, upcoming: upcomingCount)
    }

    static func agendaSummary(due: Int, upcoming: Int) -> String {
        switch (due, upcoming) {
        case (0, 0):
            return "Nothing scheduled"
        case (let d, 0):
            return "\(d) due"
        case (0, let u):
            return "\(u) upcoming"
        case (let d, let u):
            return "\(d) due · \(u) upcoming"
        }
    }

    static func weekday(_ date: Date) -> String {
        withLock { weekdayOnly.string(from: date) }
    }

    static func monthDay(_ date: Date) -> String {
        withLock { monthDayOnly.string(from: date) }
    }

    static func isoDay(_ date: Date) -> String {
        withLock { isoDayFormatter.string(from: date) }
    }

    static func sectionDay(_ date: Date, relativeTo now: Date) -> String {
        let cal = Calendar.current
        if cal.component(.year, from: date) == cal.component(.year, from: now) {
            return withLock { sectionDaySameYear.string(from: date) }
        }
        return withLock { sectionDayWithYear.string(from: date) }
    }

    static func composerDate(_ date: Date, relativeTo now: Date = Date()) -> String {
        let day = sectionDay(date, relativeTo: now)
        let time = withLock { clock24.string(from: date) }
        return "\(day) · \(time)"
    }

    static func syncedTimestamp(_ date: Date, relativeTo now: Date) -> String {
        let time = withLock { clock24.string(from: date) }
        if calendarDayDiff(from: now, to: date) == 0 {
            return "Updated \(time)"
        }
        let cal = Calendar.current
        let day: String
        if cal.component(.year, from: date) == cal.component(.year, from: now) {
            day = withLock { shortMonthDay.string(from: date) }
        } else {
            day = withLock { shortMonthDayWithYear.string(from: date) }
        }
        return "Updated \(day), \(time)"
    }

    static func schedule(for reminder: Reminder, now: Date) -> String {
        guard let date = reminder.dueDate else {
            return reminder.dueRaw == ReminderLine.undatedDue ? "No date" : reminder.dueRaw
        }
        if date <= now {
            return overdueText(elapsed: now.timeIntervalSince(date))
        }
        let time = withLock { clock24.string(from: date) }
        let remaining = date.timeIntervalSince(now)
        let mins = max(1, Int(ceil(remaining / 60)))
        let relative: String
        if mins < 60 {
            relative = "In \(mins)m"
        } else if remaining < 24 * 3600 {
            let hours = max(1, Int(remaining / 3600))
            relative = "In \(hours)h"
        } else {
            let days = max(1, calendarDayDiff(from: now, to: date))
            relative = days == 1 ? "In 1 day" : "In \(days) days"
        }
        return "\(time) · \(relative)"
    }

    static func overdueText(elapsed: TimeInterval) -> String {
        let mins = max(0, Int(elapsed / 60))
        if mins < 1 { return "Due now" }
        if mins < 60 { return "Overdue by \(mins)m" }
        if mins < 24 * 60 { return "Overdue by \(mins / 60)h" }
        return "Overdue by \(mins / (24 * 60))d"
    }

    static func calendarDayDiff(from start: Date, to end: Date) -> Int {
        let cal = Calendar.current
        let a = cal.startOfDay(for: start)
        let b = cal.startOfDay(for: end)
        return cal.dateComponents([.day], from: a, to: b).day ?? 0
    }

    static func completedDayTitle(_ date: Date?, relativeTo now: Date) -> String {
        guard let date else { return "Earlier" }
        let diff = calendarDayDiff(from: now, to: date)
        if diff == 0 { return "Today" }
        if diff == -1 { return "Yesterday" }
        return sectionDay(date, relativeTo: now)
    }

    static func completedCaption(for entry: CompletedEntry, relativeTo now: Date) -> String {
        let completedPart: String
        if let completedAt = entry.completedAt {
            let time = withLock { clock24.string(from: completedAt) }
            completedPart = "Completed \(time)"
        } else {
            completedPart = "Completed"
        }

        let dueRaw = entry.tsv.due
        guard !dueRaw.isEmpty, dueRaw != ReminderLine.undatedDue else {
            return completedPart
        }

        let duePart: String
        if let dueDate = entry.dueDate {
            let reference = entry.completedAt ?? now
            let dayDiff = abs(calendarDayDiff(from: reference, to: dueDate))
            let cal = Calendar.current
            if dayDiff <= 6 {
                duePart = "was due \(withLock { shortWeekdayClock.string(from: dueDate) })"
            } else if cal.component(.year, from: dueDate) == cal.component(.year, from: now) {
                duePart = "was due \(withLock { shortMonthDayClock.string(from: dueDate) })"
            } else {
                duePart = "was due \(withLock { shortMonthDayWithYearClock.string(from: dueDate) })"
            }
        } else {
            duePart = "was due \(dueRaw)"
        }

        return "\(completedPart) · \(duePart)"
    }
}
