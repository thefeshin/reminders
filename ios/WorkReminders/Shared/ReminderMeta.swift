import Foundation

// MARK: - RepeatRule

struct RepeatRule: Codable, Equatable, Hashable, Sendable {
    enum Unit: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
        case day
        case week
        case month
        case year
        case weekday
    }

    let unit: Unit
    let every: Int

    init(unit: Unit, every: Int = 1) {
        self.unit = unit
        self.every = unit == .weekday ? 1 : max(1, every)
    }

    private enum CodingKeys: String, CodingKey {
        case every
        case unit
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedUnit = try container.decode(Unit.self, forKey: .unit)
        let decodedEvery = try container.decode(Int.self, forKey: .every)
        guard decodedEvery >= 1 else {
            throw DecodingError.dataCorruptedError(
                forKey: .every,
                in: container,
                debugDescription: "RepeatRule.every must be >= 1"
            )
        }
        self.unit = decodedUnit
        self.every = decodedUnit == .weekday ? 1 : decodedEvery
    }

    var shortLabel: String {
        switch (unit, every) {
        case (.weekday, _):
            return "Weekdays"
        case (.day, 1):
            return "Daily"
        case (.day, let n):
            return "Every \(n) days"
        case (.week, 1):
            return "Weekly"
        case (.week, let n):
            return "Every \(n) weeks"
        case (.month, 1):
            return "Monthly"
        case (.month, let n):
            return "Every \(n) months"
        case (.year, 1):
            return "Yearly"
        case (.year, let n):
            return "Every \(n) years"
        }
    }

    /// Returns the first occurrence strictly after `now`, always advancing from
    /// the original `due` so end-of-month and leap-day schedules never drift.
    func nextDue(after due: Date, now: Date, calendar: Calendar = .current) -> Date {
        let maxSteps = 100_000

        if unit == .weekday {
            for step in 1...maxSteps {
                guard let candidate = calendar.date(byAdding: .day, value: step, to: due) else {
                    break
                }
                if candidate > now && !calendar.isDateInWeekend(candidate) {
                    return candidate
                }
            }
            // Fallback if `due` is centuries in the past: next weekday after `now`.
            for step in 1...14 {
                if let candidate = calendar.date(byAdding: .day, value: step, to: now),
                   !calendar.isDateInWeekend(candidate) {
                    return candidate
                }
            }
            return now.addingTimeInterval(86_400)
        }

        let component: Calendar.Component
        let multiplier: Int
        switch unit {
        case .day:
            component = .day
            multiplier = every
        case .week:
            component = .day
            multiplier = every * 7
        case .month:
            component = .month
            multiplier = every
        case .year:
            component = .year
            multiplier = every
        case .weekday:
            component = .day
            multiplier = 1
        }

        for k in 1...maxSteps {
            let (delta, overflow) = k.multipliedReportingOverflow(by: multiplier)
            if overflow { break }
            guard let candidate = calendar.date(byAdding: component, value: delta, to: due) else {
                break
            }
            if candidate > now {
                return candidate
            }
        }

        return calendar.date(byAdding: component, value: multiplier, to: now)
            ?? now.addingTimeInterval(86_400)
    }
}

// MARK: - Subtask

struct Subtask: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var title: String
    var done: Bool

    init(id: String, title: String, done: Bool = false) {
        self.id = id
        self.title = title
        self.done = done
    }

    private static let idAlphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")

    static func makeID(existing: Set<String>) -> String {
        var rng = SystemRandomNumberGenerator()
        while true {
            let candidate = String((0..<6).map { _ in idAlphabet.randomElement(using: &rng)! })
            if !existing.contains(candidate) {
                return candidate
            }
        }
    }
}

// MARK: - ReminderMeta

struct ReminderMeta: Equatable, Hashable, Sendable {
    var repeatRule: RepeatRule?
    var subtasks: [Subtask]
    var completedAt: String?

    static let empty = ReminderMeta(repeatRule: nil, subtasks: [], completedAt: nil)

    init(
        repeatRule: RepeatRule? = nil,
        subtasks: [Subtask] = [],
        completedAt: String? = nil
    ) {
        self.repeatRule = repeatRule
        self.subtasks = subtasks
        self.completedAt = (completedAt?.isEmpty == false) ? completedAt : nil
    }

    var isEmpty: Bool {
        repeatRule == nil && subtasks.isEmpty
    }

    static func decode(_ field: String) -> ReminderMeta {
        guard !field.isEmpty, let data = field.data(using: .utf8) else {
            return .empty
        }
        guard let decoded = try? JSONDecoder().decode(WireMetaDecode.self, from: data) else {
            return .empty
        }
        return ReminderMeta(
            repeatRule: decoded.repeatRule,
            subtasks: decoded.subtasks ?? [],
            completedAt: decoded.completedAt
        )
    }

    var encodedField: String {
        let cleanCompletedAt = (completedAt?.isEmpty == false) ? completedAt : nil
        guard repeatRule != nil || !subtasks.isEmpty || cleanCompletedAt != nil else {
            return ""
        }
        let wire = WireMetaEncode(
            completedAt: cleanCompletedAt,
            repeatRule: repeatRule,
            subtasks: subtasks.isEmpty ? nil : subtasks
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(wire),
              let string = String(data: data, encoding: .utf8) else {
            return ""
        }
        return string
    }
}

private struct WireMetaEncode: Encodable {
    let completedAt: String?
    let repeatRule: RepeatRule?
    let subtasks: [Subtask]?

    private enum CodingKeys: String, CodingKey {
        case completedAt
        case repeatRule = "repeat"
        case subtasks
    }
}

private struct LenientDecode<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        self.value = try? T(from: decoder)
    }
}

private struct WireMetaDecode: Decodable {
    let completedAt: String?
    let repeatRule: RepeatRule?
    let subtasks: [Subtask]?

    private enum CodingKeys: String, CodingKey {
        case completedAt
        case repeatRule = "repeat"
        case subtasks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawCompletedAt = (try? container.decodeIfPresent(LenientDecode<String>.self, forKey: .completedAt))?.value
        self.completedAt = (rawCompletedAt?.isEmpty == false) ? rawCompletedAt : nil
        self.repeatRule = (try? container.decodeIfPresent(LenientDecode<RepeatRule>.self, forKey: .repeatRule))?.value
        if let rawSubtasks = try? container.decodeIfPresent([LenientDecode<Subtask>].self, forKey: .subtasks) {
            self.subtasks = rawSubtasks.compactMap(\.value).filter { !$0.id.isEmpty && !$0.title.isEmpty }
        } else {
            self.subtasks = nil
        }
    }
}
