import Foundation

// MARK: - CompletedEntry

struct CompletedEntry: Identifiable, Equatable, Hashable, Sendable {
    let line: String
    let tsv: ReminderTSVLine
    let completedAt: Date?

    var id: String { line }

    var title: String { tsv.title }
    var notes: String { tsv.notes }
    var subtasks: [Subtask] { tsv.meta.subtasks }
    var dueRaw: String { tsv.due }
    var dueDate: Date? { ReminderTSVLine.parseDue(tsv.due) }
}

// MARK: - CompletedLog

enum CompletedLog {
    static func splitLines(_ text: String) -> [String] {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }).map { line -> String in
            line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
        }
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// Creates a completed-log snapshot of a reminder line.
    /// Keeps the original due and subtasks, drops any repeat rule, and sets `completedAt`.
    static func entry(for line: ReminderTSVLine, completedAt: Date) -> ReminderTSVLine {
        let meta = ReminderMeta(
            repeatRule: nil,
            subtasks: line.meta.subtasks,
            completedAt: ReminderTSVLine.formatDue(completedAt)
        )
        return ReminderTSVLine(
            id: line.id,
            due: line.due,
            title: line.title,
            notesField: line.notesField,
            meta: meta
        )
    }

    /// Appends a completed entry line at the end of `text` (newest last in the file).
    static func appending(_ entryLine: String, to text: String) -> String {
        var lines = splitLines(text)
        lines.append(entryLine)
        return lines.joined(separator: "\n") + "\n"
    }

    /// Removes the first matching exact line from `text`.
    static func removing(exactLine: String, from text: String) -> (text: String, removed: Bool) {
        var lines = splitLines(text)
        guard let index = lines.firstIndex(of: exactLine) else {
            return (text: text, removed: false)
        }
        lines.remove(at: index)
        let output = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        return (text: output, removed: true)
    }

    /// Parses all valid completed entries, sorted by `completedAt` descending
    /// (most recently appended first on ties; unparsable dates last).
    static func entries(in text: String) -> [CompletedEntry] {
        var indexed: [(index: Int, entry: CompletedEntry)] = []
        for (index, line) in splitLines(text).enumerated() {
            guard let tsv = ReminderTSVLine(line: line) else { continue }
            let completedAt = tsv.meta.completedAt.flatMap(ReminderTSVLine.parseDue)
            indexed.append((index: index, entry: CompletedEntry(line: line, tsv: tsv, completedAt: completedAt)))
        }
        indexed.sort { lhs, rhs in
            switch (lhs.entry.completedAt, rhs.entry.completedAt) {
            case let (l?, r?):
                if l != r { return l > r }
                return lhs.index > rhs.index
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.index > rhs.index
            }
        }
        return indexed.map(\.entry)
    }

    /// Builds an active `reminders.tsv` line from a completed entry:
    /// strips `completedAt`, keeps title/due/notes/subtasks, and keeps `id` unless it
    /// already exists in `existingIDs` (in which case a fresh id is generated from title).
    static func restoredLine(
        from entry: ReminderTSVLine,
        existingIDs: Set<String>
    ) -> String {
        let restoredID: String
        if !entry.id.isEmpty && !existingIDs.contains(entry.id) {
            restoredID = entry.id
        } else {
            restoredID = ReminderLine.makeID(title: entry.title, existingIDs: existingIDs)
        }
        var restoredMeta = entry.meta
        restoredMeta.completedAt = nil
        return ReminderTSVLine(
            id: restoredID,
            due: entry.due,
            title: entry.title,
            notesField: entry.notesField,
            meta: restoredMeta
        ).text
    }

    /// Merges two `completed.tsv` texts as the union of lines, dropping exact duplicates
    /// while preserving order (folder lines first, then new device lines).
    static func merging(folder: String, device: String) -> String {
        var seen = Set<String>()
        var result: [String] = []
        for line in splitLines(folder) where !line.isEmpty {
            if seen.insert(line).inserted {
                result.append(line)
            }
        }
        for line in splitLines(device) where !line.isEmpty {
            if seen.insert(line).inserted {
                result.append(line)
            }
        }
        return result.isEmpty ? "" : result.joined(separator: "\n") + "\n"
    }
}
