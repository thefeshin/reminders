import Foundation

// MARK: - ReminderTSVLine

struct ReminderTSVLine: Equatable, Hashable, Sendable {
    static let undatedDue = "someday"

    var id: String
    var due: String
    var title: String
    var notesField: String
    var meta: ReminderMeta
    var extraColumns: [String]

    init(
        id: String,
        due: String,
        title: String,
        notesField: String = "",
        meta: ReminderMeta = .empty,
        extraColumns: [String] = []
    ) {
        self.id = id
        self.due = due.isEmpty ? Self.undatedDue : due
        self.title = title
        self.notesField = notesField
        self.meta = meta
        self.extraColumns = extraColumns
    }

    init?(line: String) {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 3, !fields[0].isEmpty, !fields[2].isEmpty else {
            return nil
        }
        self.id = fields[0]
        self.due = fields[1].isEmpty ? Self.undatedDue : fields[1]
        self.title = fields[2]
        self.notesField = fields.count >= 4 ? fields[3] : ""
        self.meta = fields.count >= 5 ? ReminderMeta.decode(fields[4]) : .empty
        self.extraColumns = fields.count >= 6 ? Array(fields[5...]) : []
    }

    var notes: String {
        NotesCodec.notes(fromField: notesField)
    }

    var text: String {
        let metaField = meta.encodedField
        if !extraColumns.isEmpty {
            let suffix = extraColumns.joined(separator: "\t")
            return "\(id)\t\(due)\t\(title)\t\(notesField)\t\(metaField)\t\(suffix)"
        }
        if metaField.isEmpty {
            if notesField.isEmpty {
                return "\(id)\t\(due)\t\(title)"
            }
            return "\(id)\t\(due)\t\(title)\t\(notesField)"
        }
        return "\(id)\t\(due)\t\(title)\t\(notesField)\t\(metaField)"
    }

    // MARK: - Line Splitting & BOM Stripping

    /// Canonical line splitter for `reminders.tsv`, `completed.tsv`, and `notified`:
    /// - Strips at most one leading UTF-8 BOM (`U+FEFF`).
    /// - Splits on `\r\n`, `\r`, and `\n`.
    /// - Drops the single trailing empty element produced by a final line ending.
    static func splitLines(_ text: String) -> [String] {
        var scalars = text.unicodeScalars[...]
        if scalars.first == UnicodeScalar(0xFEFF) {
            scalars = scalars.dropFirst()
        }
        guard !scalars.isEmpty else { return [] }

        var lines: [String] = []
        var lineStart = scalars.startIndex
        var idx = lineStart

        while idx < scalars.endIndex {
            let sc = scalars[idx]
            if sc == "\r" {
                lines.append(String(scalars[lineStart..<idx]))
                let next = scalars.index(after: idx)
                if next < scalars.endIndex && scalars[next] == "\n" {
                    idx = scalars.index(after: next)
                } else {
                    idx = next
                }
                lineStart = idx
            } else if sc == "\n" {
                lines.append(String(scalars[lineStart..<idx]))
                idx = scalars.index(after: idx)
                lineStart = idx
            } else {
                idx = scalars.index(after: idx)
            }
        }

        if lineStart < scalars.endIndex {
            lines.append(String(scalars[lineStart..<scalars.endIndex]))
        }
        return lines
    }

    // MARK: - Mutations

    func advancedForCompletion(
        now: Date,
        calendar: Calendar = RepeatRule.defaultCalendar
    ) -> (line: ReminderTSVLine, nextDue: Date)? {
        guard let rule = meta.repeatRule,
              let currentDue = Self.parseDue(due, timeZone: calendar.timeZone) else {
            return nil
        }
        let nextDue = rule.nextDue(after: currentDue, now: now, calendar: calendar)
        let resetSubtasks = meta.subtasks.map { Subtask(id: $0.id, title: $0.title, done: false) }
        var updated = self
        updated.due = Self.formatDue(nextDue, timeZone: calendar.timeZone)
        var nextMeta = meta
        nextMeta.repeatRule = rule
        nextMeta.subtasks = resetSubtasks
        nextMeta.completedAt = nil
        updated.meta = nextMeta
        return (line: updated, nextDue: nextDue)
    }

    func togglingSubtask(id subtaskID: String) -> ReminderTSVLine? {
        guard let index = meta.subtasks.firstIndex(where: { $0.id == subtaskID }) else {
            return nil
        }
        var updated = self
        updated.meta.subtasks[index].done.toggle()
        return updated
    }

    func settingSubtask(id subtaskID: String, done: Bool) -> ReminderTSVLine? {
        guard let index = meta.subtasks.firstIndex(where: { $0.id == subtaskID }) else {
            return nil
        }
        var updated = self
        updated.meta.subtasks[index].done = done
        return updated
    }

    // MARK: - Strict Due Date Parsing & Formatting

    private static func asciiDigit(_ byte: UInt8) -> Int? {
        guard byte >= 48 && byte <= 57 else { return nil } // '0'...'9'
        return Int(byte - 48)
    }

    private static func daysInGregorianMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12:
            return 31
        case 4, 6, 9, 11:
            return 30
        case 2:
            let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            return isLeap ? 29 : 28
        default:
            return 0
        }
    }

    /// Strictly parses `yyyy-MM-dd HH:mm` (zero-padded ASCII digits, real Gregorian
    /// date with year 0001–9999, hour 00–23, minute 00–59) in the given time zone.
    /// Nonexistent DST gap times move forward by the gap; ambiguous fall-back times
    /// resolve to the earlier instant.
    static func parseDue(_ raw: String, timeZone: TimeZone = .autoupdatingCurrent) -> Date? {
        let bytes = Array(raw.utf8)
        guard bytes.count == 16,
              bytes[4] == 45,  // '-'
              bytes[7] == 45,  // '-'
              bytes[10] == 32, // ' '
              bytes[13] == 58  // ':'
        else {
            return nil
        }

        guard let y0 = asciiDigit(bytes[0]),
              let y1 = asciiDigit(bytes[1]),
              let y2 = asciiDigit(bytes[2]),
              let y3 = asciiDigit(bytes[3]),
              let m0 = asciiDigit(bytes[5]),
              let m1 = asciiDigit(bytes[6]),
              let d0 = asciiDigit(bytes[8]),
              let d1 = asciiDigit(bytes[9]),
              let h0 = asciiDigit(bytes[11]),
              let h1 = asciiDigit(bytes[12]),
              let min0 = asciiDigit(bytes[14]),
              let min1 = asciiDigit(bytes[15])
        else {
            return nil
        }

        let year = y0 * 1000 + y1 * 100 + y2 * 10 + y3
        let month = m0 * 10 + m1
        let day = d0 * 10 + d1
        let hour = h0 * 10 + h1
        let minute = min0 * 10 + min1

        guard year >= 1,
              (1...12).contains(month),
              (1...daysInGregorianMonth(year: year, month: month)).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute)
        else {
            return nil
        }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = DateComponents(
            calendar: cal,
            timeZone: timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: 0
        )
        return cal.date(from: comps)
    }

    static func formatDue(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        return String(format: "%04d-%02d-%02d %02d:%02d", year, month, day, hour, minute)
    }
}
