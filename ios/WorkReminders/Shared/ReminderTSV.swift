import Foundation

// MARK: - ReminderTSVLine

struct ReminderTSVLine: Equatable, Hashable, Sendable {
    var id: String
    var due: String
    var title: String
    var notesField: String
    var meta: ReminderMeta

    init(
        id: String,
        due: String,
        title: String,
        notesField: String = "",
        meta: ReminderMeta = .empty
    ) {
        self.id = id
        self.due = due
        self.title = title
        self.notesField = notesField
        self.meta = meta
    }

    init?(line: String) {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 3, !fields[0].isEmpty, !fields[2].isEmpty else {
            return nil
        }
        self.id = fields[0]
        self.due = fields[1]
        self.title = fields[2]
        self.notesField = fields.count >= 4 ? fields[3] : ""
        self.meta = fields.count >= 5 ? ReminderMeta.decode(fields[4]) : .empty
    }

    var notes: String {
        NotesCodec.notes(fromField: notesField)
    }

    var text: String {
        let metaField = meta.encodedField
        if metaField.isEmpty {
            if notesField.isEmpty {
                return "\(id)\t\(due)\t\(title)"
            }
            return "\(id)\t\(due)\t\(title)\t\(notesField)"
        }
        return "\(id)\t\(due)\t\(title)\t\(notesField)\t\(metaField)"
    }

    // MARK: - Mutations

    func advancedForCompletion(
        now: Date,
        calendar: Calendar = .current
    ) -> (line: ReminderTSVLine, nextDue: Date)? {
        guard let rule = meta.repeatRule,
              let currentDue = Self.parseDue(due) else {
            return nil
        }
        let nextDue = rule.nextDue(after: currentDue, now: now, calendar: calendar)
        let resetSubtasks = meta.subtasks.map { Subtask(id: $0.id, title: $0.title, done: false) }
        var updated = self
        updated.due = Self.formatDue(nextDue)
        updated.meta = ReminderMeta(repeatRule: rule, subtasks: resetSubtasks)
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

    // MARK: - Due Date Formatting

    private static let formatterLock = NSLock()
    private static let dueFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static func parseDue(_ raw: String) -> Date? {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return dueFormatter.date(from: raw)
    }

    static func formatDue(_ date: Date) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return dueFormatter.string(from: date)
    }
}
